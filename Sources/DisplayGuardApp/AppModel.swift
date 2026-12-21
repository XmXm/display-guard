import AppKit
import DisplayGuardCore
import SwiftUI

/// UI state for the menu bar panel and the Settings window; a thin layer over
/// `DisplayGuardEngine`.
@MainActor
final class AppModel: ObservableObject {
    static let logFileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/display-guard.log")

    @Published private(set) var cards: [DisplayCardState] = []
    @Published private(set) var status: PanelStatus = .noDisplays
    @Published private(set) var guardEnabled = true
    @Published private(set) var applying = false
    @Published private(set) var logs: [LogEntry] = []
    @Published private(set) var showAllModes: Set<String> = []
    @Published private(set) var notice: String?
    @Published private(set) var language: ResolvedLanguage = .en
    @Published private(set) var languageSetting: AppLanguage = .system
    @Published private(set) var retryDelays: [Double] = DisplayGuardConfig.defaultRetryDelays
    @Published private(set) var settingsRows: [SettingsDisplayRow] = []
    /// HiDPI override state per online display UUID.
    @Published private(set) var hidpi: [String: HiDPIOverrideStatus] = [:]
    @Published private(set) var hidpiBusy = false
    /// An override changed this session: macOS needs a reconnect or sign-out.
    @Published private(set) var hidpiNeedsReconnect = false

    let engine: DisplayGuardEngine
    var onDismissPanel: (() -> Void)?
    private let preferredLanguages: () -> [String]
    private let hidpiStatus: (ExternalDisplay) -> HiDPIOverrideStatus?
    private let hidpiRunner: PrivilegedRunner
    private let hidpiBackupDirectory: URL
    private var refreshQueued = false
    private var actionError: String?

    var l10n: L10n { L10n(language: language) }
    var configPath: String { (engine.configURL.path as NSString).abbreviatingWithTildeInPath }
    var logPath: String { (Self.logFileURL.path as NSString).abbreviatingWithTildeInPath }

    init(
        engine: DisplayGuardEngine,
        preferredLanguages: @escaping () -> [String] = { Locale.preferredLanguages },
        hidpiStatus: @escaping (ExternalDisplay) -> HiDPIOverrideStatus? = AppModel.liveHiDPIStatus,
        hidpiRunner: PrivilegedRunner = AdministratorScriptRunner(),
        hidpiBackupDirectory: URL = HiDPIOverride.defaultBackupDirectory
    ) {
        self.engine = engine
        self.preferredLanguages = preferredLanguages
        self.hidpiStatus = hidpiStatus
        self.hidpiRunner = hidpiRunner
        self.hidpiBackupDirectory = hidpiBackupDirectory
        engine.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.queueRefresh() }
        }
        engine.logger.onAppend = { [weak self] _ in
            MainActor.assumeIsolated { self?.logs = engine.logger.entries }
        }
        logs = engine.logger.entries
        refresh()
    }

    /// The running app: real displays, system events, config watching.
    static func live() -> AppModel {
        let url = DisplayGuardConfig.defaultURL
        let logger = RingLogger(forward: StdoutLogger())
        var config = DisplayGuardConfig(displays: [])
        var configError: String?
        do {
            config = try DisplayGuardEngine.loadConfig(at: url)
        } catch {
            configError = "\(error)"
            config.guardEnabled = false
            logger.error("\(error); guard paused until the file is fixed")
        }
        logger.info("DisplayGuard app starting, config \(url.path), \(config.displays.count) display(s), guard \(config.guardEnabled ? "on" : "paused")")
        let engine = DisplayGuardEngine.live(config: config, configURL: url, logger: logger, configError: configError)
        engine.start()
        return AppModel(engine: engine)
    }

    // MARK: State

    func refresh() {
        let config = engine.config
        languageSetting = config.language
        let resolved = config.language.resolve(preferredLanguages: preferredLanguages())
        if resolved != language {
            language = resolved
            SettingsWindowController.shared.languageChanged(L10n(language: resolved))
        }
        let snapshots = engine.snapshots()
        cards = snapshots.map { DisplayCardState.make($0, showAllModes: showAllModes.contains($0.display.uuid)) }
        settingsRows = SettingsDisplayRow.rows(config: config, online: snapshots.map(\.display))
        var overrides: [String: HiDPIOverrideStatus] = [:]
        for snapshot in snapshots {
            overrides[snapshot.display.uuid] = hidpiStatus(snapshot.display)
        }
        hidpi = overrides
        retryDelays = config.retryDelaysSeconds
        guardEnabled = engine.guardEnabled
        status = PanelStatus.make(cards: cards, guardEnabled: guardEnabled)
        applying = engine.isApplying
        if let error = engine.configError {
            notice = "\(l10n[.configInvalid]) \(error)"
        } else {
            notice = actionError
        }
    }

    private func queueRefresh() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshQueued = false
                self?.refresh()
            }
        }
    }

    // MARK: Panel actions

    func setGuardEnabled(_ enabled: Bool) {
        perform { try engine.setGuardEnabled(enabled) }
    }

    func calibrate() {
        actionError = nil
        engine.applyAll { [weak self] report in
            MainActor.assumeIsolated { self?.finish(report) }
        }
        refresh()
    }

    func retrain(_ card: DisplayCardState) {
        actionError = nil
        engine.retrain(card.display) { [weak self] report in
            MainActor.assumeIsolated { self?.finish(report) }
        }
        refresh()
    }

    func select(_ option: ResolutionOption, on card: DisplayCardState) {
        perform {
            try engine.selectResolution(option, for: card.display) { [weak self] report in
                MainActor.assumeIsolated { self?.finish(report) }
            }
        }
    }

    func select(_ option: RefreshRateOption, on card: DisplayCardState) {
        perform {
            try engine.selectRefresh(option, for: card.display) { [weak self] report in
                MainActor.assumeIsolated { self?.finish(report) }
            }
        }
    }

    func card(for uuid: String) -> DisplayCardState? {
        cards.first { $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame }
    }

    func select(_ option: ColorOption, on card: DisplayCardState) {
        perform {
            try engine.selectColor(option.mode, for: card.display) { [weak self] report in
                MainActor.assumeIsolated { self?.finish(report) }
            }
        }
    }

    func guardCurrentState(_ card: DisplayCardState) {
        perform { try engine.updateTarget(for: card.display) { _ in } }
    }

    func setShowAllModes(_ on: Bool, for card: DisplayCardState) {
        if on { showAllModes.insert(card.uuid) } else { showAllModes.remove(card.uuid) }
        refresh()
    }

    func openSettings() {
        onDismissPanel?()
        SettingsWindowController.shared.show(model: self)
    }

    func openLog() {
        onDismissPanel?()
        let url = Self.logFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    func quit() {
        engine.stop()
        NSApp.terminate(nil)
    }

    // MARK: Settings actions

    func setLanguage(_ language: AppLanguage) {
        perform { try engine.setLanguage(language) }
    }

    /// Returns false (and changes nothing) when the text is not a valid list.
    @discardableResult
    func setRetryDelays(text: String) -> Bool {
        guard let delays = RetryDelays.parse(text) else { return false }
        perform { try engine.setRetryDelays(delays) }
        return actionError == nil
    }

    func setRetrainOnConnect(_ on: Bool, uuid: String) {
        perform { try engine.updateConfiguredTarget(uuid: uuid) { $0.retrainOnConnect = on } }
    }

    func setRestoreGamma(_ on: Bool, uuid: String) {
        perform { try engine.updateConfiguredTarget(uuid: uuid) { $0.restoreGamma = on } }
    }

    func removeDisplay(uuid: String) {
        perform { try engine.removeTarget(uuid: uuid) }
    }

    func openRawConfig() {
        perform { try engine.ensureConfigFile() }
        if FileManager.default.fileExists(atPath: engine.configURL.path) {
            NSWorkspace.shared.open(engine.configURL)
        }
    }

    func revealConfig() {
        perform { try engine.ensureConfigFile() }
        NSWorkspace.shared.activateFileViewerSelecting([engine.configURL])
    }

    // MARK: HiDPI override

    nonisolated static func liveHiDPIStatus(_ display: ExternalDisplay) -> HiDPIOverrideStatus? {
        guard let target = HiDPIOverrideTarget.forDisplay(display.displayID) else { return nil }
        return try? HiDPIOverride.status(for: target)
    }

    func enableHiDPI(for display: ExternalDisplay) {
        guard let target = hidpi[display.uuid]?.target else { return }
        let modes = engine.backend.availableModes(of: display.displayID)
        runHiDPI { try HiDPIOverride.planEnable(target: target, modes: modes) }
    }

    /// Returns false (and changes nothing) when the text is not a valid even WxH.
    @discardableResult
    func addHiDPI(_ text: String, for display: ExternalDisplay) -> Bool {
        guard let target = hidpi[display.uuid]?.target, let size = try? LogicalResolution.parse(text) else { return false }
        runHiDPI { try HiDPIOverride.planInstall(target: target, adding: [size]) }
        return true
    }

    func disableHiDPI(for display: ExternalDisplay) {
        guard let target = hidpi[display.uuid]?.target else { return }
        runHiDPI { try HiDPIOverride.planRemove(target: target) }
    }

    /// Plans on the main thread, runs the privileged script (which waits for the
    /// password prompt) off it. A dismissed prompt is silent.
    private func runHiDPI(_ makePlan: () throws -> HiDPIOverridePlan) {
        actionError = nil
        let plan: HiDPIOverridePlan
        do {
            plan = try makePlan()
        } catch {
            actionError = "\(error)"
            refresh()
            return
        }
        if plan.action == .install && plan.added.isEmpty {
            refresh()
            return
        }
        hidpiBusy = true
        let runner = hidpiRunner
        let backupDirectory = hidpiBackupDirectory
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: Error?
            var backup: URL?
            do { backup = try HiDPIOverride.execute(plan, runner: runner, backupDirectory: backupDirectory) } catch { failure = error }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.hidpiBusy = false
                    switch failure {
                    case nil:
                        self.hidpiNeedsReconnect = true
                        if let backup {
                            self.engine.logger.info("HiDPI override backed up to \(backup.path)")
                        }
                        self.engine.logger.info("HiDPI override \(plan.action == .install ? "installed" : "removed"): \(plan.target.fileURL.path)")
                    case HiDPIOverrideError.cancelled?:
                        break
                    case let error?:
                        self.actionError = "\(error)"
                    }
                    self.refresh()
                }
            }
        }
    }

    // MARK: Helpers

    private func perform(_ action: () throws -> Void) {
        actionError = nil
        do {
            try action()
        } catch {
            actionError = "\(error)"
        }
        refresh()
    }

    private func finish(_ report: ReconcileReport) {
        let failures = report.outcomes.flatMap(\.errors)
        actionError = failures.isEmpty ? nil : failures.joined(separator: "; ")
        refresh()
    }
}
