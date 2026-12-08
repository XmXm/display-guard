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
    @Published private(set) var configuredDisplays: [ConfiguredDisplayRow] = []

    let engine: DisplayGuardEngine
    private let preferredLanguages: () -> [String]
    private var refreshQueued = false
    private var actionError: String?

    var l10n: L10n { L10n(language: language) }
    var configPath: String { (engine.configURL.path as NSString).abbreviatingWithTildeInPath }
    var logPath: String { (Self.logFileURL.path as NSString).abbreviatingWithTildeInPath }

    init(engine: DisplayGuardEngine, preferredLanguages: @escaping () -> [String] = { Locale.preferredLanguages }) {
        self.engine = engine
        self.preferredLanguages = preferredLanguages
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
        configuredDisplays = ConfiguredDisplayRow.rows(config: config, online: snapshots.map(\.display))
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

    func select(_ option: ModeOption, on card: DisplayCardState) {
        perform {
            try engine.selectMode(option.mode, for: card.display) { [weak self] report in
                MainActor.assumeIsolated { self?.finish(report) }
            }
        }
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
        SettingsWindowController.shared.show(model: self)
    }

    func openLog() {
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
