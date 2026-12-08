import DisplayGuardCore
import SwiftUI

/// One external display: title and status, a deviation hint only when needed,
/// then two aligned rows (label left, quiet menu right).
struct DisplayCardView: View {
    let card: DisplayCardState
    @ObservedObject var model: AppModel

    private static let labelWidth: CGFloat = 64
    private static let accessoryWidth: CGFloat = 20

    var body: some View {
        let t = model.l10n
        VStack(alignment: .leading, spacing: 7) {
            titleRow(t)
            if case .mismatch(let issues) = card.health {
                ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                    Text(t.issue(issue))
                        .font(Typo.caption)
                        .monospacedDigit()
                        .foregroundStyle(Palette.warning)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            if card.isConfigured {
                row(t[.labelResolution]) {
                    modeMenu(t)
                    Color.clear.frame(width: Self.accessoryWidth, height: 1)
                }
                row(t[.labelColor]) {
                    colorMenu(t)
                    Button {
                        model.retrain(card)
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: Self.accessoryWidth, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .disabled(model.applying || card.health == .asleep)
                    .help(t[.retrainHelp])
                    .accessibilityLabel(t[.retrainColorLink])
                }
            } else {
                HStack {
                    Text(t[.notGuarded])
                        .font(Typo.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(t[.guardCurrent]) { model.guardCurrentState(card) }
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func titleRow(_ t: L10n) -> some View {
        HStack(spacing: 6) {
            Text(card.name ?? t[.unknownDisplay])
                .font(Typo.title)
                .lineLimit(1)
            Text(card.uuidSuffix)
                .font(Typo.caption)
                .monospaced()
                .foregroundStyle(.tertiary)
            Spacer(minLength: 4)
            statusIcon(t)
                .font(.system(size: 12))
        }
    }

    @ViewBuilder
    private func statusIcon(_ t: L10n) -> some View {
        switch card.health {
        case .compliant:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help(t[.healthCompliant])
        case .mismatch:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning).help(t[.healthMismatch])
        case .unconfigured:
            Image(systemName: "circle.dashed").foregroundStyle(.secondary).help(t[.notGuarded])
        case .asleep:
            Image(systemName: "moon.zzz").foregroundStyle(.secondary).help(t[.healthAsleep])
        }
    }

    private func row<Trailing: View>(_ label: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(Typo.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: Self.labelWidth, alignment: .leading)
            Spacer(minLength: 6)
            trailing()
        }
    }

    private func modeMenu(_ t: L10n) -> some View {
        Menu {
            ForEach(card.modeGroups) { group in
                Section(t.group(group.kind)) {
                    ForEach(group.options) { option in
                        Button {
                            model.select(option, on: card)
                        } label: {
                            optionLabel(modeText(option, t), selected: option.isTarget)
                        }
                    }
                }
            }
            Divider()
            Toggle(t[.showAllModes], isOn: Binding(
                get: { model.showAllModes.contains(card.uuid) },
                set: { model.setShowAllModes($0, for: card) }
            ))
        } label: {
            QuietMenuLabel(text: card.modeTitle ?? "—")
        }
        .quietMenu()
        .disabled(model.applying)
    }

    private func colorMenu(_ t: L10n) -> some View {
        Menu {
            ForEach(card.colorOptions) { option in
                Button {
                    model.select(option, on: card)
                } label: {
                    optionLabel(option.label + (option.isCurrent && !option.isTarget ? "  · \(t[.currentTag])" : ""), selected: option.isTarget)
                }
            }
        } label: {
            QuietMenuLabel(text: card.colorTitle ?? "—")
        }
        .quietMenu()
        .disabled(model.applying || card.colorOptions.isEmpty)
    }

    private func modeText(_ option: ModeOption, _ t: L10n) -> String {
        var text = option.label
        if option.mode.isHidden { text += "  [hidden]" }
        if option.isCurrent && !option.isTarget { text += "  · \(t[.currentTag])" }
        return text
    }

    @ViewBuilder
    private func optionLabel(_ text: String, selected: Bool) -> some View {
        if selected {
            Label(text, systemImage: "checkmark")
        } else {
            Text(text)
        }
    }
}

/// Value + small chevron on a faint rounded fill: a menu that reads as a value,
/// not as a blue push button.
struct QuietMenuLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Text(text)
                .font(Typo.body)
                .monospacedDigit()
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .contentShape(Rectangle())
    }
}

extension View {
    /// A menu drawn only by its label (no bezel, no indicator square).
    func quietMenu() -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}
