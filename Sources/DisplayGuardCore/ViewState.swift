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

public struct ModeOption: Identifiable, Equatable {
    public var id: String
    public var mode: DisplayMode
    /// "2560×1440 · 75Hz"
    public var label: String
    public var isCurrent: Bool
    public var isTarget: Bool
}

public enum ModeGroupKind: String, Equatable {
    case hidpi
    case standard
}

public struct ModeGroup: Identifiable, Equatable {
    public var id: String { kind.rawValue }
    public var kind: ModeGroupKind
    public var options: [ModeOption]
}

/// Resolution menu content: HiDPI then 1x, one entry per size/refresh (a public
/// CG mode wins over a CGS-hidden duplicate). By default only "common" sizes are
/// listed: same aspect as the panel, ≥50Hz, not tiny; the current and target
/// modes are always listed.
public enum ModeGrouping {
    public static func groups(modes: [DisplayMode], current: DisplayMode?, target: DisplayTarget?, showAll: Bool) -> [ModeGroup] {
        let usable = modes.filter { $0.usableForDesktop && $0.width > 0 && $0.height > 0 }
        let native = usable.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        let nativeAspect = native.map { Double($0.pixelWidth) / Double($0.pixelHeight) } ?? 0

        func key(_ m: DisplayMode) -> String { "\(m.width)x\(m.height)-\(m.isHiDPI ? 2 : 1)-\(Format.refresh(m.refreshRate))" }
        func isCurrent(_ m: DisplayMode) -> Bool { current.map { key($0) == key(m) } ?? false }
        func isTarget(_ m: DisplayMode) -> Bool { target.map { ModeMatcher.matches(m, $0) } ?? false }
        func isCommon(_ m: DisplayMode) -> Bool {
            let aspectOK = nativeAspect == 0 || abs(Double(m.width) / Double(m.height) - nativeAspect) / nativeAspect < 0.02
            return aspectOK && m.refreshRate >= 50 && m.width >= (m.isHiDPI ? 1024 : 1280)
        }

        var unique: [String: DisplayMode] = [:]
        for mode in usable {
            if let existing = unique[key(mode)], !existing.isHidden || mode.isHidden { continue }
            unique[key(mode)] = mode
        }
        let shown = unique.values.filter { showAll || isCommon($0) || isCurrent($0) || isTarget($0) }

        return [ModeGroupKind.hidpi, .standard].compactMap { kind in
            let options = shown.filter { $0.isHiDPI == (kind == .hidpi) }
                .sorted { ($0.width, $0.height, $0.refreshRate) > ($1.width, $1.height, $1.refreshRate) }
                .map { m in
                    ModeOption(
                        id: key(m), mode: m,
                        label: "\(m.width)×\(m.height) · \(Format.refresh(m.refreshRate))Hz",
                        isCurrent: isCurrent(m), isTarget: isTarget(m)
                    )
                }
            return options.isEmpty ? nil : ModeGroup(kind: kind, options: options)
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
    public var modeTitle: String?
    public var colorTitle: String?
    public var modeGroups: [ModeGroup]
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

        return DisplayCardState(
            uuid: s.display.uuid,
            displayID: s.display.displayID,
            display: s.display,
            name: target?.name ?? s.display.name,
            uuidSuffix: String(s.display.uuid.suffix(4)),
            health: health,
            modeTitle: target.map(Format.resolution) ?? s.mode.map(Format.resolution),
            colorTitle: target.map(ColorLabel.label) ?? s.color.map(ColorLabel.label),
            modeGroups: ModeGrouping.groups(modes: s.modes, current: s.mode, target: target, showAll: showAllModes),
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

/// A configured display as listed in Settings, online or not.
public struct ConfiguredDisplayRow: Identifiable, Equatable {
    public var id: String { uuid }
    public var uuid: String
    public var name: String?
    public var presence: DisplayPresence
    /// "2560×1440 HiDPI · 75Hz · 8-bit RGB Full"
    public var targetSummary: String
    public var retrainOnConnect: Bool
    public var restoreGamma: Bool

    public static func rows(config: DisplayGuardConfig, online: [ExternalDisplay]) -> [ConfiguredDisplayRow] {
        config.displays.map { target in
            let display = online.first { $0.uuid.uppercased() == target.key }
            let presence: DisplayPresence = display.map { $0.isActive ? .online : .asleep } ?? .offline
            return ConfiguredDisplayRow(
                uuid: target.uuid,
                name: target.name ?? display?.name,
                presence: presence,
                targetSummary: Format.targetSummary(target),
                retrainOnConnect: target.retrainOnConnect,
                restoreGamma: target.restoreGamma
            )
        }
    }
}
