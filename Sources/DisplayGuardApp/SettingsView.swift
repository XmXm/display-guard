import AppKit
import DisplayGuardCore
import SwiftUI

/// One Settings window for the menu bar app: created once, reused, brought to the
/// front on every request, frame remembered between launches.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    /// Posted each time the window is shown so the view can drop any field focus.
    static let didShow = Notification.Name("DisplayGuardSettingsDidShow")
    private static let autosaveName = "DisplayGuardSettings"
    private var window: NSWindow?

    func show(model: AppModel) {
        let window = self.window ?? makeWindow(model: model)
        self.window = window
        window.title = model.l10n[.settingsTitle]
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // AppKit makes the only text field the initial first responder; start unfocused
        // (now and again after SwiftUI's first layout pass) until the user clicks a field.
        window.makeFirstResponder(nil)
        NotificationCenter.default.post(name: Self.didShow, object: nil)
        Task { @MainActor in window.makeFirstResponder(nil) }
    }

    func languageChanged(_ l10n: L10n) {
        window?.title = l10n[.settingsTitle]
    }

    private func makeWindow(model: AppModel) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        let restored = window.setFrameUsingName(Self.autosaveName)
        window.setFrameAutosaveName(Self.autosaveName)
        if !restored { window.center() }
        return window
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var delaysText = ""
    @State private var delaysInvalid = false
    @FocusState private var delaysFocused: Bool

    var body: some View {
        let t = model.l10n
        Form {
            Section(t[.sectionGeneral]) {
                Picker(t[.language], selection: Binding(get: { model.languageSetting }, set: { model.setLanguage($0) })) {
                    Text(t[.languageSystem]).tag(AppLanguage.system)
                    ForEach(L10n.languageNames, id: \.0) { language, name in
                        Text(name).tag(language)
                    }
                }
                Toggle(isOn: Binding(get: { model.guardEnabled }, set: { model.setGuardEnabled($0) })) {
                    Text(t[.autoGuard])
                    Text(t[.autoGuardFooter])
                }
                LabeledContent {
                    HStack(spacing: 8) {
                        TextField("", text: $delaysText, prompt: Text(RetryDelays.format(DisplayGuardConfig.defaultRetryDelays)))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 130)
                            .focused($delaysFocused)
                            .onSubmit(applyDelays)
                        Button(t[.apply], action: applyDelays)
                            .disabled(RetryDelays.parse(delaysText) == model.retryDelays)
                        Button(t[.resetDefault]) {
                            delaysText = RetryDelays.format(DisplayGuardConfig.defaultRetryDelays)
                            applyDelays()
                        }
                        .disabled(model.retryDelays == DisplayGuardConfig.defaultRetryDelays)
                    }
                } label: {
                    Text(t[.retryDelays])
                    Text(delaysInvalid ? t[.retryDelaysInvalid] : t[.retryDelaysFooter])
                        .foregroundStyle(delaysInvalid ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                }
            }

            Section(t[.sectionDisplays]) {
                if model.configuredDisplays.isEmpty {
                    Text(t[.displaysEmpty])
                        .foregroundStyle(.secondary)
                }
                ForEach(model.configuredDisplays) { row in
                    DisplaySettingsRow(row: row, model: model)
                }
            }

            Section(t[.sectionFiles]) {
                LabeledContent(t[.configFile]) { PathText(path: model.configPath) }
                LabeledContent(t[.logFile]) { PathText(path: model.logPath) }
                HStack {
                    Spacer()
                    Button(t[.openRawJSON], action: model.openRawConfig)
                    Button(t[.revealInFinder], action: model.revealConfig)
                    Button(t[.openLogFile], action: model.openLog)
                }
            }

            if let notice = model.notice {
                Text(notice)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 420, idealHeight: 780)
        .onAppear {
            delaysText = RetryDelays.format(model.retryDelays)
            delaysFocused = false
        }
        .onReceive(NotificationCenter.default.publisher(for: SettingsWindowController.didShow)) { _ in
            delaysFocused = false
        }
        .onChange(of: model.retryDelays) { _, delays in
            delaysText = RetryDelays.format(delays)
            delaysInvalid = false
        }
    }

    private func applyDelays() {
        delaysInvalid = !model.setRetryDelays(text: delaysText)
    }
}

struct DisplaySettingsRow: View {
    let row: ConfiguredDisplayRow
    @ObservedObject var model: AppModel

    var body: some View {
        let t = model.l10n
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.name ?? t[.unknownDisplay])
                    .fontWeight(.semibold)
                PresenceBadge(presence: row.presence, text: t.presence(row.presence))
                Spacer()
                Button(t[.remove], role: .destructive) { model.removeDisplay(uuid: row.uuid) }
                    .buttonStyle(.borderless)
                    .help(t[.removeHelp])
            }
            Text(row.uuid)
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
            Text(row.targetSummary)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            HStack(spacing: 18) {
                Toggle(t[.retrainOnConnect], isOn: Binding(
                    get: { row.retrainOnConnect },
                    set: { model.setRetrainOnConnect($0, uuid: row.uuid) }
                ))
                Toggle(t[.restoreGamma], isOn: Binding(
                    get: { row.restoreGamma },
                    set: { model.setRestoreGamma($0, uuid: row.uuid) }
                ))
            }
            .toggleStyle(.checkbox)
        }
        .padding(.vertical, 3)
    }
}

struct PresenceBadge: View {
    let presence: DisplayPresence
    let text: String

    private var color: Color {
        switch presence {
        case .online: return .green
        case .asleep: return .secondary
        case .offline: return Palette.warning
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct PathText: View {
    let path: String

    var body: some View {
        Text(path)
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }
}
