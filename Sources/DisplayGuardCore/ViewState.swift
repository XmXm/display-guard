import Foundation

// Language-neutral view models. Everything here is either structured state or a
// technical value ("2560×1440 · HiDPI · 75Hz", "8-bit RGB Full") that reads the
// same in every language; the app renders all prose through its L10n table.

/// Technical labels for CADisplay color encodings: "RGBFullRange" → "RGB Full",
/// "YCbCr444LimitedRange" → "YCbCr 4:4:4 Limited", "HDR10_422LimitedRange" → "HDR10 4:2:2 Limited".
public enum ColorLabel {
    public static func encoding(_ raw: String) -> String {
        var rest = Substring(raw)
        var range = ""
        for (suffix, label) in [("FullRange", "Full"), ("LimitedRange", "Limited")] where rest.hasSuffix(suffix) {
            rest = rest.dropLast(suffix.count)
            range = label
        }
        var parts: [String] = []
        var head = String(rest)
        if head.hasPrefix("HDR10") {
            parts.append("HDR10")
            head = String(head.dropFirst("HDR10".count)).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        }
        if head.hasPrefix("YCbCr") {
            parts.append("YCbCr")
            head = String(head.dropFirst("YCbCr".count))
        } else if head.hasPrefix("RGB") {
            parts.append("RGB")
            head = String(head.dropFirst("RGB".count))
        }
        if head.count == 3, head.allSatisfy(\.isNumber) {
            let d = Array(head)
            parts.append("\(d[0]):\(d[1]):\(d[2])")
        } else if !head.isEmpty {
            parts.append(head)
        }
        if !range.isEmpty { parts.append(range) }
        return parts.isEmpty ? raw : parts.joined(separator: " ")
    }

    /// "8-bit RGB Full"; HDR modes already carry "HDR10" in the encoding.
    public static func label(colorMode: String, bitDepth: Int, hdrMode: String) -> String {
        let text = "\(bitDepth)-bit \(encoding(colorMode))"
        let sdr = hdrMode.caseInsensitiveCompare("SDR") == .orderedSame
        return sdr || text.contains(hdrMode) ? text : "\(text) · \(hdrMode)"
    }

    public static func label(_ mode: ColorMode) -> String {
        label(colorMode: mode.colorMode, bitDepth: mode.bitDepth, hdrMode: mode.hdrMode)
    }

    public static func label(_ target: DisplayTarget) -> String {
        label(colorMode: target.colorMode, bitDepth: target.bitDepth, hdrMode: target.hdrMode)
    }
}

public enum Format {
    /// "75" for 75.0 / 74.97 rounded within 0.05, else "59.94".
    public static func refresh(_ rate: Double) -> String {
        let rounded = rate.rounded()
        return abs(rate - rounded) < 0.05 ? String(Int(rounded)) : String(format: "%.2f", rate)
    }

    /// "2560×1440 · HiDPI · 75Hz"
    public static func resolution(width: Int, height: Int, hidpi: Bool, refreshRate: Double) -> String {
        "\(width)×\(height) · \(hidpi ? "HiDPI" : "1x") · \(refresh(refreshRate))Hz"
    }

    public static func resolution(_ mode: DisplayMode) -> String {
        resolution(width: mode.width, height: mode.height, hidpi: mode.isHiDPI, refreshRate: mode.refreshRate)
    }

    public static func resolution(_ target: DisplayTarget) -> String {
        resolution(width: target.width, height: target.height, hidpi: target.hidpi, refreshRate: target.refreshRate)
    }

    /// "2560×1440 HiDPI · 75Hz · 8-bit RGB Full"
    public static func targetSummary(_ target: DisplayTarget) -> String {
        "\(target.width)×\(target.height) \(target.hidpi ? "HiDPI" : "1x") · \(refresh(target.refreshRate))Hz · \(ColorLabel.label(target))"
    }
}

/// Comma-separated retry delays as edited in Settings: "1.5, 4.0, 8.0".
public enum RetryDelays {
    public static let maximum: Double = 600

    public static func format(_ delays: [Double]) -> String {
        delays.map { value in
            (value * 10).rounded() == value * 10 ? String(format: "%.1f", value) : String(value)
        }.joined(separator: ", ")
    }

    /// nil unless every entry is a number within 0...600 and there is at least one.
    public static func parse(_ text: String) -> [Double]? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map(String.init)
        guard !parts.isEmpty else { return nil }
        var values: [Double] = []
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0, value <= maximum else { return nil }
            values.append(value)
        }
        return values.sorted()
    }
}

/// One resolution (size and scale) in the resolution menu; refresh rates are
/// chosen separately.
public struct ResolutionOption: Identifiable, Equatable {
    public var id: String
    public var width: Int
    public var height: Int
    public var isHiDPI: Bool
    /// "2560×1440"
    public var label: String
    /// One mode per refresh rate (a public CG mode wins over a hidden duplicate), highest first.
    public var modes: [DisplayMode]
    public var isCurrent: Bool
    public var isTarget: Bool

    /// Only the CGS mode table offers it.
    public var isHidden: Bool { modes.allSatisfy(\.isHidden) }

    /// The mode to switch to: the preferred refresh rate when this size has it,
    /// otherwise the highest available.
    public func mode(preferring refresh: Double?) -> DisplayMode? {
        if let refresh, let match = modes.first(where: { ModeMatcher.refreshMatches($0.refreshRate, refresh) }) {
            return match
        }
        return modes.first
    }
}

public enum ModeGroupKind: String, Equatable {
    case hidpi
    case standard
}

public struct ModeGroup: Identifiable, Equatable {
    public var id: String { kind.rawValue }
    public var kind: ModeGroupKind
    public var options: [ResolutionOption]
}

/// Resolution menu content: HiDPI then 1x, one entry per size and scale.
///
/// By default only a curated set is listed: sizes at the panel's aspect ratio
/// (<2%), with a ≥50Hz mode, not tiny, picked near common widths and scale points
/// (100/90/80/75/67/62.5/50 % of the panel) with neighbours at least 64 pt apart.
/// The current and target sizes are always listed. `showAll` lists every size.
public enum ModeGrouping {
    static let standardWidths = [3840, 3440, 3008, 2560, 2304, 2048, 1920, 1680, 1600, 1440, 1280]
    static let scalePoints = [1.0, 0.9, 0.8, 0.75, 2.0 / 3.0, 0.625, 0.5]
    static let minimumGap = 64

    struct SizeKey: Hashable {
        var width: Int
        var height: Int
        var isHiDPI: Bool
    }

    public static func groups(modes: [DisplayMode], current: DisplayMode?, target: DisplayTarget?, showAll: Bool) -> [ModeGroup] {
        let usable = modes.filter { $0.usableForDesktop && $0.width > 0 && $0.height > 0 }
        let byKey = Dictionary(grouping: usable) { SizeKey(width: $0.width, height: $0.height, isHiDPI: $0.isHiDPI) }
        let currentKey = current.map { SizeKey(width: $0.width, height: $0.height, isHiDPI: $0.isHiDPI) }
        let targetKey = target.map { SizeKey(width: $0.width, height: $0.height, isHiDPI: $0.hidpi) }

        let native = usable.filter { !$0.isHiDPI }.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            ?? usable.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        let nativeWidth = native?.pixelWidth ?? 0
        let nativeAspect = native.map { Double($0.pixelWidth) / Double($0.pixelHeight) } ?? 0

        func isCommon(_ key: SizeKey) -> Bool {
            let aspectOK = nativeAspect == 0 || abs(Double(key.width) / Double(key.height) - nativeAspect) / nativeAspect < 0.02
            let fastEnough = byKey[key]?.contains { $0.refreshRate >= 50 } ?? false
            return aspectOK && fastEnough && key.width >= (key.isHiDPI ? 1024 : 1280)
        }

        return [ModeGroupKind.hidpi, .standard].compactMap { kind in
            let keys = byKey.keys.filter { $0.isHiDPI == (kind == .hidpi) }
            var shown: Set<SizeKey>
            if showAll {
                shown = Set(keys)
            } else {
                shown = curated(keys.filter(isCommon), nativeWidth: nativeWidth)
                for key in [currentKey, targetKey].compactMap({ $0 }) where keys.contains(key) {
                    shown.insert(key)
                }
            }
            let options = shown.sorted { ($0.width, $0.height) > ($1.width, $1.height) }.map { key in
                ResolutionOption(
                    id: "\(key.width)x\(key.height)-\(key.isHiDPI ? 2 : 1)",
                    width: key.width, height: key.height, isHiDPI: key.isHiDPI,
                    label: "\(key.width)×\(key.height)",
                    modes: refreshVariants(byKey[key] ?? []),
                    isCurrent: key == currentKey, isTarget: key == targetKey
                )
            }
            return options.isEmpty ? nil : ModeGroup(kind: kind, options: options)
        }
    }

    /// Standard widths first, then scale points of the native width; each anchor
    /// takes the closest size within 1%, skipping sizes too close to a pick.
    static func curated(_ keys: [SizeKey], nativeWidth: Int) -> Set<SizeKey> {
        let anchors = standardWidths + scalePoints.map { Int((Double(nativeWidth) * $0).rounded()) }
        var picked: [SizeKey] = []
        for anchor in anchors {
            guard let best = keys.min(by: { abs($0.width - anchor) < abs($1.width - anchor) }),
                  abs(best.width - anchor) <= max(16, anchor / 100),
                  !picked.contains(where: { abs($0.width - best.width) < minimumGap }) else { continue }
            picked.append(best)
        }
        return Set(picked)
    }

    /// One mode per refresh rate, public before hidden, highest rate first.
    static func refreshVariants(_ modes: [DisplayMode]) -> [DisplayMode] {
        var best: [String: DisplayMode] = [:]
        for mode in modes {
            let key = Format.refresh(mode.refreshRate)
            if let existing = best[key], !existing.isHidden || mode.isHidden { continue }
            best[key] = mode
        }
        return best.values.sorted { $0.refreshRate > $1.refreshRate }
    }
}

public struct RefreshRateOption: Identifiable, Equatable {
    public var id: String { label }
    public var rate: Double
    /// "75 Hz"
    public var label: String
    public var mode: DisplayMode
    public var isCurrent: Bool
    public var isTarget: Bool
}

public enum RefreshRateOptions {
    /// Refresh rates available at one resolution, highest first.
    public static func options(for resolution: ResolutionOption?, current: DisplayMode?, target: DisplayTarget?) -> [RefreshRateOption] {
        guard let resolution else { return [] }
        return resolution.modes.map { mode in
            RefreshRateOption(
                rate: mode.refreshRate,
                label: "\(Format.refresh(mode.refreshRate)) Hz",
                mode: mode,
                isCurrent: current.map { $0.width == mode.width && $0.height == mode.height && $0.isHiDPI == mode.isHiDPI
                    && Format.refresh($0.refreshRate) == Format.refresh(mode.refreshRate) } ?? false,
                isTarget: target.map { ModeMatcher.matches(mode, $0) } ?? false
            )
        }
    }
}

public struct ColorOption: Identifiable, Equatable {
    public var id: String
    public var mode: ColorMode
    public var label: String
    public var isCurrent: Bool
    public var isTarget: Bool
}

public enum ColorOptions {
    /// Encodings available at the current timing, one per encoding/depth/HDR.
    public static func options(current: ColorMode?, modes: [ColorMode], target: DisplayTarget?) -> [ColorOption] {
        guard let current else { return [] }
        var best: [String: ColorMode] = [:]
        for mode in modes where mode.width == current.width && mode.height == current.height
            && mode.isVRR == current.isVRR && ModeMatcher.refreshMatches(mode.refreshRate, current.refreshRate) {
            let key = "\(mode.colorMode)-\(mode.bitDepth)-\(mode.hdrMode)"
            if let existing = best[key], abs(existing.refreshRate - current.refreshRate) <= abs(mode.refreshRate - current.refreshRate) { continue }
            best[key] = mode
        }
        return best.map { key, mode in
            ColorOption(
                id: key, mode: mode, label: ColorLabel.label(mode),
                isCurrent: mode.colorMode == current.colorMode && mode.bitDepth == current.bitDepth && mode.hdrMode == current.hdrMode,
                isTarget: target.map { ModeMatcher.colorMatches(mode, $0) } ?? false
            )
        }.sorted { a, b in
            let sa = sortKey(a.mode), sb = sortKey(b.mode)
            return sa != sb ? sa.lexicographicallyPrecedes(sb) : a.label < b.label
        }
    }

    /// SDR first, RGB before YCbCr, full before limited, lower depth first.
    private static func sortKey(_ m: ColorMode) -> [Int] {
        let raw = m.colorMode.lowercased()
        return [
            m.hdrMode.caseInsensitiveCompare("SDR") == .orderedSame ? 0 : 1,
            raw.hasPrefix("rgb") ? 0 : 1,
            raw.contains("full") ? 0 : 1,
            m.bitDepth,
        ]
    }
}

/// One way a display deviates from its target; values are technical labels.
public enum DeviationIssue: Equatable {
    case resolution(current: String, target: String)
    case color(current: String, target: String)
    case resolutionUnreadable
    case colorUnreadable
}

public enum DisplayHealth: Equatable {
    case compliant
    case mismatch([DeviationIssue])
    case unconfigured
    /// Online but not drawable (display sleep): nothing to judge or fix right now.
    case asleep
}

public struct DisplayCardState: Identifiable, Equatable {
    public var id: String { uuid }
    public var uuid: String
    public var displayID: UInt32
    public var display: ExternalDisplay
    /// Target name, else the system's display name; nil when neither is known.
    public var name: String?
    /// Last 4 characters of the UUID.
    public var uuidSuffix: String
    public var health: DisplayHealth
    /// The target (what the menus select), else the live value; nil when unknown.
    /// "2560×1440 · HiDPI"
    public var modeTitle: String?
    /// "75Hz"
    public var refreshTitle: String?
    public var colorTitle: String?
    public var modeGroups: [ModeGroup]
    /// Rates for the selected (target, else current) resolution.
    public var refreshOptions: [RefreshRateOption]
    public var colorOptions: [ColorOption]
    public var isConfigured: Bool

    public static func make(_ s: DisplaySnapshot, showAllModes: Bool) -> DisplayCardState {
        let target = s.target
        var issues: [DeviationIssue] = []
        if let target, s.display.isActive {
            if let mode = s.mode {
                if !ModeMatcher.matches(mode, target) {
                    issues.append(.resolution(current: Format.resolution(mode), target: Format.resolution(target)))
                }
            } else {
                issues.append(.resolutionUnreadable)
            }
            if let color = s.color {
                if !ModeMatcher.colorMatches(color, target) {
                    issues.append(.color(current: ColorLabel.label(color), target: ColorLabel.label(target)))
                }
            } else {
                issues.append(.colorUnreadable)
            }
        }
        let health: DisplayHealth
        if target == nil {
            health = .unconfigured
        } else if !s.display.isActive {
            health = .asleep
        } else {
            health = issues.isEmpty ? .compliant : .mismatch(issues)
        }

        let groups = ModeGrouping.groups(modes: s.modes, current: s.mode, target: target, showAll: showAllModes)
        let selected = groups.flatMap(\.options).first { target == nil ? $0.isCurrent : $0.isTarget }
        let sizeTitle: (Int, Int, Bool) -> String = { "\($0)×\($1) · \($2 ? "HiDPI" : "1x")" }

        return DisplayCardState(
            uuid: s.display.uuid,
            displayID: s.display.displayID,
            display: s.display,
            name: target?.name ?? s.display.name,
            uuidSuffix: String(s.display.uuid.suffix(4)),
            health: health,
            modeTitle: target.map { sizeTitle($0.width, $0.height, $0.hidpi) } ?? s.mode.map { sizeTitle($0.width, $0.height, $0.isHiDPI) },
            refreshTitle: (target?.refreshRate ?? s.mode?.refreshRate).map { "\(Format.refresh($0))Hz" },
            colorTitle: target.map(ColorLabel.label) ?? s.color.map(ColorLabel.label),
            modeGroups: groups,
            refreshOptions: RefreshRateOptions.options(for: selected, current: s.mode, target: target),
            colorOptions: ColorOptions.options(current: s.color, modes: s.colorModes, target: target),
            isConfigured: target != nil
        )
    }
}

/// Overall state for the header and the menu bar icon.
public enum PanelStatus: Equatable {
    case paused
    case noDisplays
    case allCompliant
    case issues(Int)
    case unconfigured
    case asleep

    /// SF Symbol for the menu bar.
    public var symbol: String {
        switch self {
        case .allCompliant, .noDisplays, .unconfigured, .asleep: return "display.2"
        case .issues: return "display.trianglebadge.exclamationmark"
        case .paused: return "pause.rectangle"
        }
    }

    public static func make(cards: [DisplayCardState], guardEnabled: Bool) -> PanelStatus {
        guard guardEnabled else { return .paused }
        guard !cards.isEmpty else { return .noDisplays }
        let issues = cards.filter { if case .mismatch = $0.health { return true } else { return false } }.count
        if issues > 0 { return .issues(issues) }
        let configured = cards.filter(\.isConfigured)
        if configured.isEmpty { return .unconfigured }
        return configured.allSatisfy { $0.health == .asleep } ? .asleep : .allCompliant
    }
}

public enum DisplayPresence: Equatable {
    case online
    case asleep
    case offline
}

/// A display as listed in Settings: every configured display (online or not),
/// then online displays that are not guarded yet.
public struct SettingsDisplayRow: Identifiable, Equatable {
    public var id: String { uuid }
    public var uuid: String
    public var displayID: UInt32?
    public var name: String?
    public var presence: DisplayPresence
    public var isConfigured: Bool
    /// "2560×1440 HiDPI · 75Hz · 8-bit RGB Full"; nil when not configured.
    public var targetSummary: String?
    public var retrainOnConnect: Bool
    public var restoreGamma: Bool

    public static func rows(config: DisplayGuardConfig, online: [ExternalDisplay]) -> [SettingsDisplayRow] {
        func presence(_ display: ExternalDisplay?) -> DisplayPresence {
            display.map { $0.isActive ? .online : .asleep } ?? .offline
        }
        let configured = config.displays.map { target -> SettingsDisplayRow in
            let display = online.first { $0.uuid.uppercased() == target.key }
            return SettingsDisplayRow(
                uuid: target.uuid,
                displayID: display?.displayID,
                name: target.name ?? display?.name,
                presence: presence(display),
                isConfigured: true,
                targetSummary: Format.targetSummary(target),
                retrainOnConnect: target.retrainOnConnect,
                restoreGamma: target.restoreGamma
            )
        }
        let unguarded = online.filter { config.target(forUUID: $0.uuid) == nil }.map { display in
            SettingsDisplayRow(
                uuid: display.uuid, displayID: display.displayID, name: display.name, presence: presence(display),
                isConfigured: false, targetSummary: nil, retrainOnConnect: false, restoreGamma: true
            )
        }
        return configured + unguarded
    }
}
