import DisplayGuardCore
import SwiftUI

/// Three type sizes per card: title, body, caption. Numbers use tabular digits.
enum Typo {
    static let title = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 12)
    static let caption = Font.system(size: 11)
    static let log = Font.system(size: 10.5, design: .monospaced)
}

enum Palette {
    /// Soft amber for deviations; readable on light and dark backgrounds.
    static let warning = Color(nsColor: .systemOrange)
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    @State private var showLogs: Bool

    init(model: AppModel, logsInitiallyExpanded: Bool = false) {
        self.model = model
        _showLogs = State(initialValue: logsInitiallyExpanded)
    }

    var body: some View {
        let t = model.l10n
        VStack(spacing: 0) {
            HeaderView(model: model)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            if let notice = model.notice {
                Text(notice)
                    .font(Typo.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }

            Divider()

            VStack(spacing: 8) {
                if model.cards.isEmpty {
                    Text(t[.noDisplays])
                        .font(Typo.body)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                } else {
                    ForEach(model.cards) { card in
                        DisplayCardView(card: card, model: model)
                    }
                }
            }
            .padding(10)

            Divider()

            LogSection(entries: model.logs, l10n: t, isExpanded: $showLogs)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)

            Divider()

            HStack(spacing: 14) {
                Button(t[.settings], action: model.openSettings)
                Button(t[.logs], action: model.openLog)
                Spacer()
                Button(t[.quit], action: model.quit)
            }
            .buttonStyle(.borderless)
            .font(Typo.caption)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 330)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.refresh() }
    }
}

struct HeaderView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let t = model.l10n
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("DisplayGuard")
                    .font(Typo.title)
                StatusLine(status: model.status, text: t.status(model.status))
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { model.guardEnabled }, set: { model.setGuardEnabled($0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help(model.guardEnabled ? t[.guardHelpOn] : t[.guardHelpOff])
            Button(action: model.calibrate) {
                ZStack {
                    Text(t[.calibrate]).opacity(model.applying ? 0 : 1)
                    if model.applying {
                        ProgressView().controlSize(.mini)
                    }
                }
            }
            .controlSize(.small)
            .disabled(model.applying)
            .help(t[.calibrateHelp])
        }
    }
}

struct StatusLine: View {
    let status: PanelStatus
    let text: String

    private var color: Color {
        switch status {
        case .allCompliant: return .green
        case .issues: return Palette.warning
        case .paused, .noDisplays, .unconfigured, .asleep: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(Typo.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct LogSection: View {
    let entries: [LogEntry]
    let l10n: L10n
    @Binding var isExpanded: Bool

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            // Hugs short logs; scrolls once the lines exceed the cap.
            ViewThatFits(in: .vertical) {
                lines
                ScrollView { lines }
            }
            .frame(maxHeight: 116)
        } label: {
            Text(l10n[.recentLogs])
                .font(Typo.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { isExpanded.toggle() }
        }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 3) {
            if entries.isEmpty {
                Text(l10n[.noLogs])
                    .font(Typo.log)
                    .foregroundStyle(.tertiary)
            }
            ForEach(entries.suffix(20).reversed()) { entry in
                Text("\(Self.time.string(from: entry.date))  \(entry.message)")
                    .font(Typo.log)
                    .foregroundStyle(color(entry.level))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }

    private func color(_ level: LogLevel) -> Color {
        switch level {
        case .error: return .red
        case .warn: return Palette.warning
        case .info, .debug: return .secondary
        }
    }
}
