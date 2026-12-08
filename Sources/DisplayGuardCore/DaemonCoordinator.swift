import CoreGraphics
import Foundation

public protocol Cancellable: AnyObject {
    func cancel()
}

public protocol Scheduler: AnyObject {
    /// Monotonic seconds.
    var now: Double { get }
    @discardableResult
    func schedule(after seconds: Double, _ work: @escaping () -> Void) -> Cancellable
}

/// Runs work on the main queue (the daemon's run loop thread).
public final class MainQueueScheduler: Scheduler {
    private final class Token: Cancellable {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }

    public init() {}

    public var now: Double { ProcessInfo.processInfo.systemUptime }

    @discardableResult
    public func schedule(after seconds: Double, _ work: @escaping () -> Void) -> Cancellable {
        let item = DispatchWorkItem(block: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return Token(item)
    }
}

/// Where reconcile passes run. Completions always arrive on the caller's (main) thread.
public protocol PassExecutor: AnyObject {
    func execute(_ work: @escaping () -> ReconcileReport, completion: @escaping (ReconcileReport) -> Void)
}

/// Serial background queue: passes never overlap and the main thread (UI, events) stays free.
public final class SerialQueueExecutor: PassExecutor {
    private let queue = DispatchQueue(label: "display-guard.reconcile", qos: .userInitiated)

    public init() {}

    public func execute(_ work: @escaping () -> ReconcileReport, completion: @escaping (ReconcileReport) -> Void) {
        queue.async {
            let report = work()
            DispatchQueue.main.async { completion(report) }
        }
    }
}

/// Runs passes synchronously (CLI one-shots and tests).
public final class InlineExecutor: PassExecutor {
    public init() {}

    public func execute(_ work: @escaping () -> ReconcileReport, completion: @escaping (ReconcileReport) -> Void) {
        completion(work())
    }
}

/// Turns display/wake events into debounced, staged reconcile passes. Main thread only.
///
/// - `.addFlag` marks a `retrainOnConnect` display for one retrain, and every
///   display for a gamma restore; consumed by the first pass that reconciles it.
/// - Wake marks a gamma restore (never a retrain). An `.addFlag` within
///   `wakeGrace` seconds of a wake (either order) is the display waking up,
///   not a power-cycle, so it gets no retrain.
/// - `.setModeFlag`/`.enabledFlag` while one of our passes runs, or on a display
///   we changed within the cooldown, are our own echo and ignored; otherwise they
///   schedule a plain burst.
/// - Any new event cancels pending passes and restarts the burst (debounce);
///   pending retrain/gamma flags survive the restart.
/// - While the guard is disabled, events are ignored; manual passes still run.
public final class DaemonCoordinator {
    public private(set) var config: DisplayGuardConfig
    public private(set) var guardEnabled: Bool
    private let reconciler: Reconciler
    private let scheduler: Scheduler
    private let executor: PassExecutor
    private let logger: Logger
    private let selfChangeCooldown: Double
    private let wakeGrace: Double

    private var burstTasks: [Cancellable] = []
    private var cooldownUntil: [UInt32: Double] = [:]
    private var pendingRetrain: [String: Double] = [:] // uuid -> time of .addFlag
    private var lastWake: Double?
    private var pendingGammaRestore = false
    private var passesInFlight = 0

    /// Every pass's report, newest last (tests and diagnostics).
    public private(set) var history: [ReconcileReport] = []
    /// Called on the main thread after every pass.
    public var onPassFinished: ((ReconcileReport) -> Void)?

    public init(
        config: DisplayGuardConfig,
        reconciler: Reconciler,
        scheduler: Scheduler,
        executor: PassExecutor = InlineExecutor(),
        logger: Logger,
        selfChangeCooldown: Double = 2.5,
        wakeGrace: Double = 15
    ) {
        self.config = config
        self.guardEnabled = config.guardEnabled
        self.reconciler = reconciler
        self.scheduler = scheduler
        self.executor = executor
        self.logger = logger
        self.selfChangeCooldown = selfChangeCooldown
        self.wakeGrace = wakeGrace
    }

    public var isBusy: Bool { passesInFlight > 0 }

    /// One plain reconcile shortly after startup (no retrain, no forced gamma restore).
    public func start(initialDelay: Double = 1.0) {
        guard guardEnabled else {
            logger.info("guard is paused; no startup pass")
            return
        }
        scheduler.schedule(after: initialDelay) { [weak self] in
            self?.runScheduledPass(label: "startup", consumePending: false, isLast: false)
        }
    }

    /// Replaces the targets used by every later pass (pending passes included).
    public func updateConfig(_ newConfig: DisplayGuardConfig) {
        config = newConfig
        if newConfig.guardEnabled != guardEnabled {
            setGuardEnabled(newConfig.guardEnabled)
        }
    }

    public func setGuardEnabled(_ enabled: Bool) {
        guard enabled != guardEnabled else { return }
        guardEnabled = enabled
        config.guardEnabled = enabled
        if enabled {
            logger.info("guard resumed")
            schedulePass(reason: "resume", after: 0.3)
        } else {
            logger.info("guard paused")
            cancelAll()
            pendingRetrain.removeAll()
            pendingGammaRestore = false
        }
    }

    /// Our own change is about to happen on this display: ignore its echo.
    public func markSelfChange(displayID: UInt32) {
        cooldownUntil[displayID] = scheduler.now + selfChangeCooldown
    }

    /// One plain pass soon (config edited on disk, guard resumed).
    public func schedulePass(reason: String, after delay: Double = 0.3) {
        guard guardEnabled else { return }
        cancelAll()
        burstTasks.append(scheduler.schedule(after: delay) { [weak self] in
            self?.runScheduledPass(label: reason, consumePending: false, isLast: false)
        })
    }

    /// A user-requested pass; runs even while the guard is paused.
    public func runManual(label: String, request: ReconcileRequest, completion: ((ReconcileReport) -> Void)? = nil) {
        execute(label: label, request: request) { report in completion?(report) }
    }

    public func handleReconfiguration(displayID: UInt32, flags: CGDisplayChangeSummaryFlags) {
        if flags.contains(.beginConfigurationFlag) { return }
        guard let uuid = reconciler.backend.uuid(for: displayID)?.uppercased(),
              let target = config.target(forUUID: uuid) else {
            return
        }
        let label = "\(target.name ?? uuid.prefix(8).description) id=\(displayID)"
        guard guardEnabled else {
            logger.debug("event: \(label) flags=0x\(String(flags.rawValue, radix: 16)) ignored (guard paused)")
            return
        }

        if flags.contains(.addFlag) {
            logger.info("event: \(label) connected (flags=0x\(String(flags.rawValue, radix: 16)))")
            if target.retrainOnConnect {
                if let lastWake, scheduler.now - lastWake < wakeGrace {
                    logger.info("event: \(label) reconnected right after wake, no retrain")
                } else {
                    pendingRetrain[uuid] = scheduler.now
                }
            }
            pendingGammaRestore = true
            scheduleBurst(reason: "hotplug \(label)")
            return
        }
        if flags.contains(.removeFlag) {
            logger.info("event: \(label) disconnected")
            return
        }
        guard !flags.intersection([.setModeFlag, .enabledFlag]).isEmpty else { return }
        if passesInFlight > 0 {
            logger.debug("event: \(label) reconfigured during our pass, ignored")
            return
        }
        if let until = cooldownUntil[displayID], scheduler.now < until {
            logger.debug("event: \(label) reconfigured by us (cooldown), ignored")
            return
        }
        logger.info("event: \(label) reconfigured externally (flags=0x\(String(flags.rawValue, radix: 16)))")
        scheduleBurst(reason: "reconfigure \(label)")
    }

    public func handleWake(_ source: String) {
        guard guardEnabled else {
            logger.debug("event: \(source) ignored (guard paused)")
            return
        }
        logger.info("event: \(source)")
        let now = scheduler.now
        lastWake = now
        pendingRetrain = pendingRetrain.filter { now - $0.value >= wakeGrace }
        pendingGammaRestore = true
        scheduleBurst(reason: source)
    }

    public func cancelAll() {
        burstTasks.forEach { $0.cancel() }
        burstTasks.removeAll()
    }

    private func scheduleBurst(reason: String) {
        cancelAll()
        let delays = config.sortedRetryDelays
        logger.debug("schedule \(delays.count) passes for \(reason)")
        for (index, delay) in delays.enumerated() {
            let isLast = index == delays.count - 1
            let label = "\(reason) pass \(index + 1)/\(delays.count)"
            burstTasks.append(scheduler.schedule(after: delay) { [weak self] in
                self?.runScheduledPass(label: label, consumePending: true, isLast: isLast)
            })
        }
    }

    private func runScheduledPass(label: String, consumePending: Bool, isLast: Bool) {
        guard guardEnabled else { return }
        var request = ReconcileRequest()
        let dispatchedAt = scheduler.now
        if consumePending {
            request.retrainUUIDs = Set(pendingRetrain.keys)
            request.forceGammaRestore = pendingGammaRestore
            pendingGammaRestore = false
        }
        execute(label: label, request: request) { [weak self] report in
            guard let self, consumePending else { return }
            let reconciled = Set(report.outcomes.filter { !$0.retrainDeferred }.map { $0.uuid.uppercased() })
            // Only drop marks this pass actually served; a newer .addFlag keeps its own.
            self.pendingRetrain = self.pendingRetrain.filter { uuid, markedAt in
                markedAt > dispatchedAt || (!isLast && !reconciled.contains(uuid))
            }
        }
    }

    private func execute(label: String, request: ReconcileRequest, completion: @escaping (ReconcileReport) -> Void) {
        let config = self.config
        let reconciler = self.reconciler
        passesInFlight += 1
        executor.execute({ reconciler.run(config: config, request: request) }) { [weak self] report in
            guard let self else { return }
            self.passesInFlight -= 1
            self.history.append(report)
            let now = self.scheduler.now
            for outcome in report.outcomes where outcome.changed {
                self.cooldownUntil[outcome.displayID] = now + self.selfChangeCooldown
            }
            self.log(label: label, report: report)
            completion(report)
            self.onPassFinished?(report)
        }
    }

    private func log(label: String, report: ReconcileReport) {
        let failures = report.outcomes.filter { !$0.succeeded }
        if report.changed || !failures.isEmpty {
            let changed = report.outcomes.filter(\.changed).map { $0.uuid.prefix(8) }.joined(separator: ",")
            logger.info("\(label): changed=[\(changed)] gamma=\(report.gammaRestored) failed=\(failures.count) offline=\(report.offline.count) inactive=\(report.inactive.count)")
        } else {
            logger.info("\(label): steady (\(report.outcomes.count) ok, \(report.offline.count) offline, \(report.inactive.count) inactive)")
        }
    }
}
