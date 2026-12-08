import Foundation

public struct ReconcileRequest {
    /// Only these UUIDs (uppercased); nil = every configured display.
    public var uuidFilter: Set<String>?
    /// UUIDs (uppercased) that get one link retrain this pass. Callers decide
    /// (hotplug: only `retrainOnConnect` targets; UI button: the chosen display).
    public var retrainUUIDs: Set<String>
    /// Restore ColorSync gamma even if nothing changed (hotplug / wake).
    public var forceGammaRestore: Bool
    /// Report what would change without touching any display.
    public var dryRun: Bool

    public init(uuidFilter: Set<String>? = nil, retrainUUIDs: Set<String> = [], forceGammaRestore: Bool = false, dryRun: Bool = false) {
        self.uuidFilter = uuidFilter
        self.retrainUUIDs = retrainUUIDs
        self.forceGammaRestore = forceGammaRestore
        self.dryRun = dryRun
    }
}

public struct DisplayOutcome: Equatable {
    public var uuid: String
    public var displayID: UInt32
    public var retrained = false
    public var modeChanged = false
    public var colorChanged = false
    /// A retrain was requested but CADisplay was not ready; keep it for the next pass.
    public var retrainDeferred = false
    public var errors: [String] = []

    public init(uuid: String, displayID: UInt32) {
        self.uuid = uuid
        self.displayID = displayID
    }

    public var changed: Bool { retrained || modeChanged || colorChanged }
    public var succeeded: Bool { errors.isEmpty }
}

public struct ReconcileReport: Equatable {
    public var outcomes: [DisplayOutcome] = []
    /// Configured (and selected) UUIDs that are not online.
    public var offline: [String] = []
    /// Online but not active (asleep); skipped, not a failure, retried later.
    public var inactive: [String] = []
    public var gammaRestored = false

    public init() {}

    public var succeeded: Bool { outcomes.allSatisfy(\.succeeded) }
    public var changed: Bool { outcomes.contains(where: \.changed) || gammaRestored }
}

/// Brings online displays to their configured target. Order per display:
/// CG resolution/HiDPI/refresh → optional one-shot link retrain (encoding toggle,
/// never a CG mode change) → CADisplay color encoding (always checked
/// independently) → one global ColorSync gamma restore.
public final class Reconciler {
    public let backend: DisplayBackend
    private let logger: Logger
    private let pollInterval: Double
    private let pollTimeout: Double
    private let retrainPause: Double
    private let settleDelay: Double

    public init(
        backend: DisplayBackend,
        logger: Logger,
        pollInterval: Double = 0.1,
        pollTimeout: Double = 2.0,
        retrainPause: Double = 0.4,
        settleDelay: Double = 0.5
    ) {
        self.backend = backend
        self.logger = logger
        self.pollInterval = pollInterval
        self.pollTimeout = pollTimeout
        self.retrainPause = retrainPause
        self.settleDelay = settleDelay
    }

    @discardableResult
    public func run(config: DisplayGuardConfig, request: ReconcileRequest = ReconcileRequest()) -> ReconcileReport {
        var report = ReconcileReport()
        var online: [String: ExternalDisplay] = [:]
        for display in backend.externalDisplays() where online[display.uuid.uppercased()] == nil {
            online[display.uuid.uppercased()] = display
        }

        var gammaWanted = false
        for target in config.displays {
            if let filter = request.uuidFilter, !filter.contains(target.key) { continue }
            guard let display = online[target.key] else {
                report.offline.append(target.uuid)
                continue
            }
            guard display.isActive else {
                report.inactive.append(target.uuid)
                logger.info("\(target.name ?? display.uuid.prefix(8).description): online but inactive, skipped")
                continue
            }
            let outcome = reconcile(
                display: display,
                target: target,
                allowRetrain: request.retrainUUIDs.contains(target.key),
                dryRun: request.dryRun
            )
            report.outcomes.append(outcome)
            if target.restoreGamma && (outcome.changed || request.forceGammaRestore) {
                gammaWanted = true
            }
        }

        if gammaWanted {
            if request.dryRun {
                logger.info("dry-run: would restore ColorSync gamma")
            } else {
                backend.restoreColorSyncSettings()
                report.gammaRestored = true
                logger.info("restored ColorSync gamma settings")
            }
        }
        return report
    }

    public func reconcile(display: ExternalDisplay, target: DisplayTarget, allowRetrain: Bool, dryRun: Bool) -> DisplayOutcome {
        var out = DisplayOutcome(uuid: display.uuid, displayID: display.displayID)
        let label = "\(target.name ?? display.name ?? "display") [\(display.uuid.prefix(8)) id=\(display.displayID)]"
        let prefix = dryRun ? "dry-run: would " : ""
        let id = display.displayID

        // Step 1: resolution / HiDPI / refresh rate. Only ever switches to the target mode.
        if let current = backend.currentMode(of: id) {
            if ModeMatcher.matches(current, target) {
                logger.debug("\(label): mode ok \(current)")
            } else if let targetMode = ModeMatcher.bestMode(for: target, in: backend.availableModes(of: id)) {
                logger.info("\(label): \(prefix)switch mode \(current) -> \(targetMode)")
                if dryRun {
                    out.modeChanged = true
                } else {
                    do {
                        try backend.setMode(targetMode, on: id)
                        out.modeChanged = true
                        if !waitForMode(target, on: id) {
                            out.errors.append("mode did not settle to \(targetMode)")
                            logger.error("\(label): mode did not settle to \(targetMode)")
                        }
                    } catch {
                        out.errors.append("set mode failed: \(error)")
                        logger.error("\(label): set mode failed: \(error)")
                    }
                }
            } else {
                out.errors.append("target mode \(target.summary) not offered by display")
                logger.error("\(label): no CG mode matches \(target.width)x\(target.height) \(target.hidpi ? "HiDPI" : "1x") @\(target.refreshRate)Hz")
            }
        } else {
            out.errors.append("cannot read current CG mode")
            logger.error("\(label): cannot read current CG mode")
        }

        if out.modeChanged && !dryRun {
            backend.sleep(settleDelay)
        }

        // Retrain: never touches the CG mode (leaving the HiDPI backing mode can make
        // macOS stop offering it). Instead re-encode the link at the current timing.
        if allowRetrain {
            retrainLink(target: target, id: id, label: label, dryRun: dryRun, outcome: &out)
        }

        // Step 2: color encoding, checked regardless of what step 1 did.
        ensureColor(target: target, id: id, label: label, dryRun: dryRun, outcome: &out)
        return out
    }

    /// Switches the CADisplay encoding to another SDR encoding at the current timing
    /// and lets step 2 switch it back, forcing one HDMI link renegotiation. If the
    /// encoding is already off-target, step 2's own switch is the retrain.
    private func retrainLink(target: DisplayTarget, id: UInt32, label: String, dryRun: Bool, outcome out: inout DisplayOutcome) {
        guard let current = backend.currentColorMode(of: id), current.isReady else {
            out.retrainDeferred = true
            logger.info("\(label): CADisplay not ready yet, retrain deferred to the next pass")
            return
        }
        guard ModeMatcher.colorMatches(current, target) else {
            logger.info("\(label): encoding is \(current.colorMode); the color fix itself retrains the link")
            return
        }
        guard let alt = ModeMatcher.retrainColorMode(for: target, current: current, in: backend.availableColorModes(of: id)) else {
            logger.warn("\(label): no alternate SDR encoding at current timing, skipping retrain")
            return
        }
        logger.info("\(label): \(dryRun ? "dry-run: would " : "")retrain link via \(alt.colorMode) -> \(target.colorMode)")
        if dryRun {
            out.retrained = true
            return
        }
        do {
            try backend.setColorMode(alt, on: id)
            out.retrained = true
        } catch {
            out.errors.append("retrain failed: \(error)")
            logger.error("\(label): retrain failed: \(error)")
            return
        }
        _ = poll { self.backend.currentColorMode(of: id)?.id == alt.id }
        backend.sleep(retrainPause)
    }

    private func ensureColor(target: DisplayTarget, id: UInt32, label: String, dryRun: Bool, outcome out: inout DisplayOutcome) {
        guard let current = backend.currentColorMode(of: id) else {
            out.errors.append("CADisplay state unavailable")
            logger.error("\(label): CADisplay state unavailable")
            return
        }
        guard current.isReady else {
            // Transient while the link comes up after wake/hotplug; the next pass retries.
            out.errors.append("CADisplay timing not ready")
            logger.info("\(label): CADisplay timing not ready yet (0x0), will retry")
            return
        }
        if ModeMatcher.colorMatches(current, target) {
            logger.debug("\(label): color ok \(current)")
            return
        }
        guard let wanted = ModeMatcher.bestColorMode(for: target, current: current, in: backend.availableColorModes(of: id)) else {
            out.errors.append("no CADisplay mode with \(target.colorMode) \(target.bitDepth)-bit \(target.hdrMode) at current timing")
            logger.error("\(label): no CADisplay mode \(target.colorMode) \(target.bitDepth)-bit \(target.hdrMode) matching \(current)")
            return
        }
        logger.info("\(label): \(dryRun ? "dry-run: would " : "")switch color \(current) -> \(wanted)")
        if dryRun {
            out.colorChanged = true
            return
        }
        do {
            try backend.setColorMode(wanted, on: id)
            out.colorChanged = true
        } catch {
            out.errors.append("set color mode failed: \(error)")
            logger.error("\(label): set color mode failed: \(error)")
            return
        }
        let ok = poll {
            guard let now = self.backend.currentColorMode(of: id) else { return false }
            return ModeMatcher.colorMatches(now, target)
        }
        if ok {
            logger.info("\(label): color verified \(target.colorMode) \(target.bitDepth)-bit \(target.hdrMode)")
        } else {
            let seen = backend.currentColorMode(of: id).map(\.description) ?? "unknown"
            out.errors.append("color mode not verified (still \(seen))")
            logger.error("\(label): color mode not verified, still \(seen)")
        }
    }

    private func waitForMode(_ target: DisplayTarget, on id: UInt32) -> Bool {
        poll {
            guard let mode = self.backend.currentMode(of: id) else { return false }
            return ModeMatcher.matches(mode, target)
        }
    }

    /// Checks immediately, then every `pollInterval` until `pollTimeout`.
    private func poll(_ condition: () -> Bool) -> Bool {
        let attempts = max(1, Int((pollTimeout / pollInterval).rounded()))
        for attempt in 0...attempts {
            if condition() { return true }
            if attempt < attempts { backend.sleep(pollInterval) }
        }
        return false
    }
}
