import AppKit
import CoreGraphics
import Foundation

/// Source of display hotplug/mode events and wake notifications.
public protocol DisplayEventSource: AnyObject {
    func start(onReconfigure: @escaping (UInt32, CGDisplayChangeSummaryFlags) -> Void, onWake: @escaping (String) -> Void)
    func stop()
}

/// CoreGraphics reconfiguration callback + NSWorkspace wake notifications.
/// Neither needs a privacy permission. Handlers run on the main thread.
public final class SystemDisplayEventSource: DisplayEventSource {
    private var onReconfigure: ((UInt32, CGDisplayChangeSummaryFlags) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var registered = false
    private let logger: Logger

    public init(logger: Logger) {
        self.logger = logger
    }

    public func start(onReconfigure: @escaping (UInt32, CGDisplayChangeSummaryFlags) -> Void, onWake: @escaping (String) -> Void) {
        self.onReconfigure = onReconfigure
        let err = CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, Unmanaged.passUnretained(self).toOpaque())
        if err == .success {
            registered = true
        } else {
            logger.error("CGDisplayRegisterReconfigurationCallback failed (\(err.rawValue)); hotplug events disabled")
        }
        let center = NSWorkspace.shared.notificationCenter
        for (name, label) in [
            (NSWorkspace.didWakeNotification, "system wake"),
            (NSWorkspace.screensDidWakeNotification, "screens wake"),
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in onWake(label) })
        }
    }

    public func stop() {
        if registered {
            CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, Unmanaged.passUnretained(self).toOpaque())
            registered = false
        }
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        onReconfigure = nil
    }

    fileprivate func deliver(_ displayID: UInt32, _ flags: CGDisplayChangeSummaryFlags) {
        onReconfigure?(displayID, flags)
    }
}

private func displayReconfigurationCallback(_ displayID: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ userInfo: UnsafeMutableRawPointer?) {
    guard let userInfo else { return }
    let source = Unmanaged<SystemDisplayEventSource>.fromOpaque(userInfo).takeUnretainedValue()
    DispatchQueue.main.async { source.deliver(displayID, flags) }
}

/// Everything the UI shows about one online external display.
public struct DisplaySnapshot: Equatable {
    public var display: ExternalDisplay
    public var mode: DisplayMode?
    public var modes: [DisplayMode]
    public var color: ColorMode?
    public var colorModes: [ColorMode]
    public var target: DisplayTarget?

    public init(display: ExternalDisplay, mode: DisplayMode?, modes: [DisplayMode], color: ColorMode?, colorModes: [ColorMode], target: DisplayTarget?) {
        self.display = display
        self.mode = mode
        self.modes = modes
        self.color = color
        self.colorModes = colorModes
        self.target = target
    }
}

/// The guard shared by the CLI daemon and the menu bar app: events → coordinator →
/// reconcile passes on a background queue, plus live config edits that are saved
/// atomically and take effect immediately. Main thread only.
public final class DisplayGuardEngine {
    public let configURL: URL
    public let backend: DisplayBackend
    public let logger: RingLogger
    public let coordinator: DaemonCoordinator
    private let eventSource: DisplayEventSource?
    private var watcher: DispatchSourceFileSystemObject?
    private var manualPasses = 0
    /// Set while the config file on disk is invalid: edits are refused so the
    /// user's file is never overwritten; cleared by a successful reload.
    public private(set) var configError: String?

    /// Main thread; after passes, config changes and display events.
    public var onChange: (() -> Void)?

    public init(
        config: DisplayGuardConfig,
        configURL: URL,
        backend: DisplayBackend,
        logger: RingLogger,
        scheduler: Scheduler,
        executor: PassExecutor,
        eventSource: DisplayEventSource?,
        reconciler: Reconciler? = nil,
        configError: String? = nil
    ) {
        self.configURL = configURL
        self.configError = configError
        self.backend = backend
        self.logger = logger
        self.eventSource = eventSource
        self.coordinator = DaemonCoordinator(
            config: config,
            reconciler: reconciler ?? Reconciler(backend: backend, logger: logger),
            scheduler: scheduler,
            executor: executor,
            logger: logger
        )
        coordinator.onPassFinished = { [weak self] _ in self?.onChange?() }
    }

    /// Real displays, background reconcile queue, system events.
    public static func live(config: DisplayGuardConfig, configURL: URL, logger: RingLogger, configError: String? = nil) -> DisplayGuardEngine {
        DisplayGuardEngine(
            config: config,
            configURL: configURL,
            backend: SystemDisplayBackend(),
            logger: logger,
            scheduler: MainQueueScheduler(),
            executor: SerialQueueExecutor(),
            eventSource: SystemDisplayEventSource(logger: logger),
            configError: configError
        )
    }

    /// The config at `url`, or an empty one when the file does not exist yet.
    public static func loadConfig(at url: URL) throws -> DisplayGuardConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return DisplayGuardConfig(displays: [])
        }
        return try DisplayGuardConfig.load(from: url)
    }

    public var config: DisplayGuardConfig { coordinator.config }
    public var guardEnabled: Bool { coordinator.guardEnabled }
    /// A user-requested pass is running.
    public var isApplying: Bool { manualPasses > 0 }

    public func start(watchConfig: Bool = true) {
        eventSource?.start(
            onReconfigure: { [weak self] id, flags in
                self?.coordinator.handleReconfiguration(displayID: id, flags: flags)
                if !flags.contains(.beginConfigurationFlag) { self?.onChange?() }
            },
            onWake: { [weak self] source in
                self?.coordinator.handleWake(source)
                self?.onChange?()
            }
        )
        if watchConfig { startWatchingConfig() }
        coordinator.start()
    }

    public func stop() {
        coordinator.cancelAll()
        eventSource?.stop()
        watcher?.cancel()
        watcher = nil
    }

    // MARK: Reading

    public func snapshots() -> [DisplaySnapshot] {
        backend.externalDisplays().map { display in
            let id = display.displayID
            return DisplaySnapshot(
                display: display,
                mode: backend.currentMode(of: id),
                modes: backend.availableModes(of: id),
                color: backend.currentColorMode(of: id),
                colorModes: backend.availableColorModes(of: id),
                target: config.target(forUUID: display.uuid)
            )
        }
    }

    // MARK: Config edits (saved atomically, applied in memory at once)

    public func setGuardEnabled(_ enabled: Bool) throws {
        var next = config
        next.guardEnabled = enabled
        try commit(next)
    }

    public func setLanguage(_ language: AppLanguage) throws {
        var next = config
        next.language = language
        try commit(next)
    }

    /// Validated by the config (non-empty, each within 0...600 s).
    public func setRetryDelays(_ delays: [Double]) throws {
        var next = config
        next.retryDelaysSeconds = delays.sorted()
        try commit(next)
    }

    /// Edits an existing target by UUID; the display may be offline.
    public func updateConfiguredTarget(uuid: String, _ edit: (inout DisplayTarget) -> Void) throws {
        var next = config
        guard var target = next.target(forUUID: uuid) else {
            throw DisplayGuardError.config("no configured display \(uuid)")
        }
        edit(&target)
        next.upsert(target)
        try commit(next)
    }

    /// Stops guarding a display (its current mode is left as is).
    public func removeTarget(uuid: String) throws {
        var next = config
        let key = uuid.uppercased()
        guard next.displays.contains(where: { $0.key == key }) else {
            throw DisplayGuardError.config("no configured display \(uuid)")
        }
        next.displays.removeAll { $0.key == key }
        try commit(next)
    }

    /// Edits (or creates) the target for `display`; a new target starts from the
    /// display's current mode with RGB full range.
    public func updateTarget(for display: ExternalDisplay, _ edit: (inout DisplayTarget) -> Void) throws {
        var next = config
        var target = next.target(forUUID: display.uuid) ?? defaultTarget(for: display)
        edit(&target)
        next.upsert(target)
        try commit(next)
    }

    /// The user picked a resolution: make it the target first (so the guard never
    /// reverts it), mark the echo as ours, then switch.
    public func selectMode(_ mode: DisplayMode, for display: ExternalDisplay, completion: ((ReconcileReport) -> Void)? = nil) throws {
        try updateTarget(for: display) { target in
            target.width = mode.width
            target.height = mode.height
            target.hidpi = mode.isHiDPI
            target.refreshRate = Self.roundedRefresh(mode.refreshRate)
        }
        apply(uuid: display.uuid, displayID: display.displayID, retrain: false, label: "user selected \(mode)", completion: completion)
    }

    /// The user picked a resolution: keep the target refresh rate when this size
    /// offers it (else the current one, else the highest available).
    public func selectResolution(_ option: ResolutionOption, for display: ExternalDisplay, completion: ((ReconcileReport) -> Void)? = nil) throws {
        let preferred = config.target(forUUID: display.uuid)?.refreshRate ?? backend.currentMode(of: display.displayID)?.refreshRate
        guard let mode = option.mode(preferring: preferred) else {
            throw DisplayGuardError.backend("no mode offered for \(option.label)")
        }
        try selectMode(mode, for: display, completion: completion)
    }

    /// The user picked a refresh rate: the resolution stays as it is.
    public func selectRefresh(_ option: RefreshRateOption, for display: ExternalDisplay, completion: ((ReconcileReport) -> Void)? = nil) throws {
        try selectMode(option.mode, for: display, completion: completion)
    }

    /// The user picked a color encoding: same order as `selectMode`.
    public func selectColor(_ color: ColorMode, for display: ExternalDisplay, completion: ((ReconcileReport) -> Void)? = nil) throws {
        try updateTarget(for: display) { target in
            target.colorMode = color.colorMode
            target.bitDepth = color.bitDepth
            target.hdrMode = color.hdrMode
        }
        apply(uuid: display.uuid, displayID: display.displayID, retrain: false, label: "user selected \(color.colorMode) \(color.bitDepth)-bit", completion: completion)
    }

    /// Writes the live config if the file does not exist yet (e.g. before opening it).
    public func ensureConfigFile() throws {
        guard !FileManager.default.fileExists(atPath: configURL.path) else { return }
        try commit(config)
    }

    /// Re-reads the config file; a valid, different config replaces the live one
    /// and triggers one pass. Returns whether anything changed.
    @discardableResult
    public func reloadConfigFromDisk() -> Bool {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return false }
        do {
            let fresh = try DisplayGuardConfig.load(from: configURL)
            let recovered = configError != nil
            configError = nil
            guard fresh != config || recovered else { return false }
            coordinator.updateConfig(fresh)
            logger.info("config reloaded from \(configURL.lastPathComponent)")
            coordinator.schedulePass(reason: "config reloaded")
            onChange?()
            return true
        } catch {
            if configError == nil { logger.error("config reload ignored: \(error)") }
            configError = "\(error)"
            onChange?()
            return false
        }
    }

    // MARK: Actions

    /// "Calibrate now": every configured display, plus a clean gamma restore.
    public func applyAll(completion: ((ReconcileReport) -> Void)? = nil) {
        runManual(label: "calibrate now", request: ReconcileRequest(forceGammaRestore: true), completion: completion)
    }

    /// One safe color-encoding retrain on this display (configured displays only).
    public func retrain(_ display: ExternalDisplay, completion: ((ReconcileReport) -> Void)? = nil) {
        apply(uuid: display.uuid, displayID: display.displayID, retrain: true, label: "retrain \(display.name ?? display.uuid.prefix(8).description)", completion: completion)
    }

    private func apply(uuid: String, displayID: UInt32, retrain: Bool, label: String, completion: ((ReconcileReport) -> Void)?) {
        let key = uuid.uppercased()
        coordinator.markSelfChange(displayID: displayID)
        runManual(
            label: label,
            request: ReconcileRequest(uuidFilter: [key], retrainUUIDs: retrain ? [key] : [], forceGammaRestore: retrain),
            completion: completion
        )
    }

    private func runManual(label: String, request: ReconcileRequest, completion: ((ReconcileReport) -> Void)?) {
        manualPasses += 1
        onChange?()
        coordinator.runManual(label: label, request: request) { [weak self] report in
            self?.manualPasses -= 1
            completion?(report)
        }
    }

    // MARK: Internals

    private func commit(_ next: DisplayGuardConfig) throws {
        if let configError {
            throw DisplayGuardError.config("fix \(configURL.path) first (\(configError))")
        }
        try next.write(to: configURL)
        coordinator.updateConfig(next)
        onChange?()
    }

    private func defaultTarget(for display: ExternalDisplay) -> DisplayTarget {
        let mode = backend.currentMode(of: display.displayID)
        return DisplayTarget(
            uuid: display.uuid,
            name: display.name,
            width: mode?.width ?? 0,
            height: mode?.height ?? 0,
            hidpi: mode?.isHiDPI ?? false,
            refreshRate: Self.roundedRefresh(mode?.refreshRate ?? 60)
        )
    }

    static func roundedRefresh(_ rate: Double) -> Double {
        let rounded = rate.rounded()
        return abs(rate - rounded) < 0.1 ? rounded : rate
    }

    /// Watches the config directory (atomic saves replace the file) and reloads.
    private func startWatchingConfig() {
        let dir = configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else {
            logger.warn("cannot watch \(dir.path) for config changes")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in self?.reloadConfigFromDisk() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
