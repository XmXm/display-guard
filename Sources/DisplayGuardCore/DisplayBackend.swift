import Foundation

/// An online external display as seen by CoreGraphics.
public struct ExternalDisplay: Equatable {
    public var displayID: UInt32
    public var uuid: String
    public var name: String?
    public var isActive: Bool

    public init(displayID: UInt32, uuid: String, name: String? = nil, isActive: Bool = true) {
        self.displayID = displayID
        self.uuid = uuid
        self.name = name
        self.isActive = isActive
    }
}

/// A CoreGraphics display mode (logical size, backing pixel size, refresh rate).
public struct DisplayMode: Equatable, CustomStringConvertible {
    public var width: Int
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double
    public var ioModeID: Int32
    public var usableForDesktop: Bool
    /// Listed only by the CGS mode table, not by CGDisplayCopyAllDisplayModes.
    public var isHidden: Bool

    public init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double, ioModeID: Int32 = 0, usableForDesktop: Bool = true, isHidden: Bool = false) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.ioModeID = ioModeID
        self.usableForDesktop = usableForDesktop
        self.isHidden = isHidden
    }

    public var isHiDPI: Bool { pixelWidth > width }

    public var description: String {
        "\(width)x\(height) \(isHiDPI ? "HiDPI (\(pixelWidth)x\(pixelHeight))" : "1x") @\(String(format: "%.2f", refreshRate))Hz\(isHidden ? " [hidden]" : "")"
    }
}

/// A CADisplay mode: link timing plus color encoding.
public struct ColorMode: Equatable, CustomStringConvertible {
    public var id: UInt64
    public var width: Int
    public var height: Int
    public var refreshRate: Double
    public var bitDepth: Int
    public var colorMode: String
    public var hdrMode: String
    public var isVRR: Bool

    public init(id: UInt64, width: Int, height: Int, refreshRate: Double, bitDepth: Int, colorMode: String, hdrMode: String, isVRR: Bool = false) {
        self.id = id
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.bitDepth = bitDepth
        self.colorMode = colorMode
        self.hdrMode = hdrMode
        self.isVRR = isVRR
    }

    /// CADisplay reports a 0x0 timing for a moment while a link comes up.
    public var isReady: Bool { width > 0 && height > 0 }

    public var description: String {
        "\(colorMode) \(bitDepth)-bit \(hdrMode) (timing \(width)x\(height) @\(String(format: "%.2f", refreshRate))Hz\(isVRR ? " VRR" : ""))"
    }
}

/// Everything the reconciler needs from the system. The real implementation is
/// `SystemDisplayBackend`; tests inject a fake.
public protocol DisplayBackend: AnyObject {
    func externalDisplays() -> [ExternalDisplay]
    func uuid(for displayID: UInt32) -> String?

    func currentMode(of displayID: UInt32) -> DisplayMode?
    func availableModes(of displayID: UInt32) -> [DisplayMode]
    func setMode(_ mode: DisplayMode, on displayID: UInt32) throws

    /// Refreshes CADisplay state before reading (`update` + `currentMode`).
    func currentColorMode(of displayID: UInt32) -> ColorMode?
    func availableColorModes(of displayID: UInt32) -> [ColorMode]
    func setColorMode(_ mode: ColorMode, on displayID: UInt32) throws

    /// Global: resets every display's gamma tables to its ColorSync profile.
    func restoreColorSyncSettings()

    func sleep(_ seconds: Double)
}

public enum ModeMatcher {
    /// Tolerance used for refresh rates (CG reports 75.0 where CADisplay reports 74.97).
    public static let refreshTolerance = 1.0

    public static func refreshMatches(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) < refreshTolerance
    }

    public static func matches(_ mode: DisplayMode, _ target: DisplayTarget) -> Bool {
        mode.width == target.width
            && mode.height == target.height
            && mode.isHiDPI == target.hidpi
            && refreshMatches(mode.refreshRate, target.refreshRate)
    }

    /// The best mode satisfying the target, preferring desktop-usable modes, then
    /// modes CG lists publicly over CGS-hidden ones, then the closest refresh rate.
    public static func bestMode(for target: DisplayTarget, in modes: [DisplayMode]) -> DisplayMode? {
        modes.filter { matches($0, target) }.min { a, b in
            if a.usableForDesktop != b.usableForDesktop { return a.usableForDesktop }
            if a.isHidden != b.isHidden { return !a.isHidden }
            return abs(a.refreshRate - target.refreshRate) < abs(b.refreshRate - target.refreshRate)
        }
    }

    public static func colorMatches(_ mode: ColorMode, _ target: DisplayTarget) -> Bool {
        mode.colorMode.caseInsensitiveCompare(target.colorMode) == .orderedSame
            && mode.bitDepth == target.bitDepth
            && mode.hdrMode.caseInsensitiveCompare(target.hdrMode) == .orderedSame
    }

    /// The CADisplay mode with the target color encoding at the current timing
    /// (size, refresh rate, VRR), so only the color encoding changes.
    public static func bestColorMode(for target: DisplayTarget, current: ColorMode, in modes: [ColorMode]) -> ColorMode? {
        modes.filter {
            $0.width == current.width
                && $0.height == current.height
                && $0.isVRR == current.isVRR
                && refreshMatches($0.refreshRate, current.refreshRate)
                && colorMatches($0, target)
        }.min { abs($0.refreshRate - current.refreshRate) < abs($1.refreshRate - current.refreshRate) }
    }

    /// A different SDR encoding at the current timing, used only to force one HDMI
    /// link renegotiation (preferring the target bit depth and the closest refresh).
    public static func retrainColorMode(for target: DisplayTarget, current: ColorMode, in modes: [ColorMode]) -> ColorMode? {
        modes.filter {
            $0.width == current.width
                && $0.height == current.height
                && $0.isVRR == current.isVRR
                && refreshMatches($0.refreshRate, current.refreshRate)
                && $0.hdrMode.caseInsensitiveCompare(target.hdrMode) == .orderedSame
                && !colorMatches($0, target)
        }.min { a, b in
            if (a.bitDepth == target.bitDepth) != (b.bitDepth == target.bitDepth) { return a.bitDepth == target.bitDepth }
            return abs(a.refreshRate - current.refreshRate) < abs(b.refreshRate - current.refreshRate)
        }
    }
}
