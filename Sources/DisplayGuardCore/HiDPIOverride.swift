import CoreGraphics
import Foundation

// System HiDPI display overrides: macOS reads extra scaled ("HiDPI") modes for a
// display model from
//   /Library/Displays/Contents/Resources/Overrides/DisplayVendorID-<hex>/DisplayProductID-<hex>
// whose `scale-resolutions` array holds big-endian backing-pixel sizes (8 bytes:
// UInt32 width, UInt32 height; 16-byte entries append flags). A logical HiDPI size
// W×H is stored as 2W×2H.
//
// Writes go through `osascript … with administrator privileges` (the native macOS
// password prompt). The script only ever touches one validated file: it creates a
// temp file with mktemp inside the root-owned vendor directory, decodes base64 into
// it, sets root:wheel 644 and renames it over the target. The approach of writing
// overrides atomically in place (never staging in /tmp) follows Crisp
// (https://github.com/didriksg/Crisp, MIT License, Copyright (c) 2026 Didrik Galteland).

public enum HiDPIOverrideError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidResolution(String)
    case invalidIdentifier(String)
    case unreadable(String)
    case cancelled
    case failed(String)

    public var description: String {
        switch self {
        case .invalidResolution(let text): return "invalid HiDPI resolution '\(text)': use an even WxH, width 640-7680, height 480-4320"
        case .invalidIdentifier(let text): return "invalid display identifier '\(text)'"
        case .unreadable(let text): return "cannot read HiDPI override: \(text)"
        case .cancelled: return "cancelled by the user"
        case .failed(let text): return "HiDPI override update failed: \(text)"
        }
    }
}

/// A logical (point) resolution offered as a HiDPI mode.
public struct LogicalResolution: Hashable, Comparable, Sendable, CustomStringConvertible {
    public static let widthRange = 640...7680
    public static let heightRange = 480...4320

    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var description: String { "\(width)×\(height)" }

    /// Larger area first, then wider first.
    public static func < (a: LogicalResolution, b: LogicalResolution) -> Bool {
        let (areaA, areaB) = (a.width * a.height, b.width * b.height)
        return areaA != areaB ? areaA > areaB : a.width > b.width
    }

    /// "2240x1260", "2240×1260" or "2240 X 1260": positive even sizes in range.
    public static func parse(_ text: String) throws -> LogicalResolution {
        let normalized = text.lowercased().replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: " ", with: "")
        let parts = normalized.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else {
            throw HiDPIOverrideError.invalidResolution(text)
        }
        let resolution = LogicalResolution(width: width, height: height)
        guard resolution.isValid else { throw HiDPIOverrideError.invalidResolution(text) }
        return resolution
    }

    public var isValid: Bool {
        width % 2 == 0 && height % 2 == 0 && Self.widthRange.contains(width) && Self.heightRange.contains(height)
    }
}

/// Identifies the override file for one display model.
public struct HiDPIOverrideTarget: Equatable, Hashable, Sendable {
    public static let defaultRoot = URL(fileURLWithPath: "/Library/Displays/Contents/Resources/Overrides")

    public var vendorID: UInt32
    public var productID: UInt32
    public var root: URL

    public init(vendorID: UInt32, productID: UInt32, root: URL = HiDPIOverrideTarget.defaultRoot) {
        self.vendorID = vendorID
        self.productID = productID
        self.root = root
    }

    /// The model of an online display, or nil when CoreGraphics does not know it.
    public static func forDisplay(_ displayID: UInt32) -> HiDPIOverrideTarget? {
        let vendor = CGDisplayVendorNumber(displayID)
        let product = CGDisplayModelNumber(displayID)
        guard vendor != 0, vendor != 0xFFFF_FFFF, product != 0xFFFF_FFFF else { return nil }
        return HiDPIOverrideTarget(vendorID: vendor, productID: product)
    }

    /// Lowercase hex without leading zeros, as macOS names the folders (vendor 0x1234 → "1234", product 0x0abc → "abc").
    public var vendorHex: String { String(vendorID, radix: 16) }
    public var productHex: String { String(productID, radix: 16) }

    public var directoryURL: URL { root.appendingPathComponent("DisplayVendorID-\(vendorHex)") }
    public var fileURL: URL { directoryURL.appendingPathComponent("DisplayProductID-\(productHex)") }
}

/// What is installed for a display model right now.
public struct HiDPIOverrideStatus: Equatable {
    public var target: HiDPIOverrideTarget
    public var installed: Bool
    /// Number of `scale-resolutions` entries (all of them, HiDPI or not).
    public var entryCount: Int
    /// Logical HiDPI sizes, largest first.
    public var resolutions: [LogicalResolution]

    public init(target: HiDPIOverrideTarget, installed: Bool, entryCount: Int, resolutions: [LogicalResolution]) {
        self.target = target
        self.installed = installed
        self.entryCount = entryCount
        self.resolutions = resolutions
    }
}

/// A planned privileged change; `dryRun` callers show it instead of running it.
public struct HiDPIOverridePlan: Equatable, Sendable {
    public enum Action: String, Equatable, Sendable {
        case install
        case remove
    }

    public var action: Action
    public var target: HiDPIOverrideTarget
    /// Final logical HiDPI sizes after the change (empty for remove).
    public var resolutions: [LogicalResolution]
    /// Sizes that are new compared with the installed override.
    public var added: [LogicalResolution]
    public var plistXML: String?
    /// The shell script run as root.
    public var script: String
}

/// Runs a script as root. The live runner uses osascript; tests inject a fake.
public protocol PrivilegedRunner: Sendable {
    func run(script: String) throws
}

/// Prompts with the native administrator dialog via `osascript`.
public struct AdministratorScriptRunner: PrivilegedRunner {
    public init() {}

    public func run(script: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", HiDPIOverride.appleScript(for: script)]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw HiDPIOverride.error(fromOsascript: message)
        }
    }
}

public enum HiDPIOverride {
    static let resolutionsKey = "scale-resolutions"

    // MARK: Reading

    public static func status(for target: HiDPIOverrideTarget) throws -> HiDPIOverrideStatus {
        guard let plist = try readPlist(at: target.fileURL) else {
            return HiDPIOverrideStatus(target: target, installed: false, entryCount: 0, resolutions: [])
        }
        let entries = plist[resolutionsKey] as? [Data] ?? []
        return HiDPIOverrideStatus(target: target, installed: true, entryCount: entries.count, resolutions: decode(entries: entries))
    }

    static func readPlist(at url: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw HiDPIOverrideError.unreadable("\(url.path) is not a dictionary")
            }
            return plist
        } catch let error as HiDPIOverrideError {
            throw error
        } catch {
            throw HiDPIOverrideError.unreadable("\(url.path): \(error.localizedDescription)")
        }
    }

    /// Logical sizes of the entries (backing pixels / 2), deduplicated, largest first.
    public static func decode(entries: [Data]) -> [LogicalResolution] {
        Array(Set(entries.compactMap(pixelSize).map {
            LogicalResolution(width: $0.width / 2, height: $0.height / 2)
        }.filter { $0.width > 0 && $0.height > 0 })).sorted()
    }

    static func pixelSize(_ entry: Data) -> (width: Int, height: Int)? {
        guard entry.count >= 8 else { return nil }
        let bytes = [UInt8](entry.prefix(8))
        func word(_ offset: Int) -> Int {
            bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        return (word(0), word(4))
    }

    static func encode(_ resolution: LogicalResolution, suffix: Data) -> Data {
        var data = Data()
        for value in [UInt32(resolution.width * 2), UInt32(resolution.height * 2)] {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        return data + suffix
    }

    // MARK: Presets and merging

    static let presetScales: [Double] = [1.0, 0.9, 0.8, 0.75, 0.625, 0.5]

    /// Standard logical HiDPI sizes for a panel: 100/90/80/75/62.5/50 % of its
    /// native width at its native aspect, even and within the valid range.
    /// 2560×1440 → 2560×1440, 2304×1296, 2048×1152, 1920×1080, 1600×900, 1280×720.
    public static func presets(nativePixelWidth: Int, nativePixelHeight: Int) -> [LogicalResolution] {
        guard nativePixelWidth > 0, nativePixelHeight > 0 else { return [] }
        let aspect = Double(nativePixelHeight) / Double(nativePixelWidth)
        func even(_ value: Double) -> Int { Int((value / 2).rounded()) * 2 }
        let sizes = presetScales.map { scale -> LogicalResolution in
            let width = even(Double(nativePixelWidth) * scale)
            return LogicalResolution(width: width, height: even(Double(width) * aspect))
        }
        return merge(sizes.filter(\.isValid), [])
    }

    /// Union without duplicates, largest area first.
    public static func merge(_ existing: [LogicalResolution], _ adding: [LogicalResolution]) -> [LogicalResolution] {
        Array(Set(existing + adding)).sorted()
    }

    /// The panel's native pixel size: the largest publicly listed 1x mode.
    public static func nativePixelSize(of modes: [DisplayMode]) -> (width: Int, height: Int)? {
        modes.filter { !$0.isHiDPI && !$0.isHidden && $0.usableForDesktop }
            .max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            .map { ($0.pixelWidth, $0.pixelHeight) }
    }

    // MARK: Plans

    /// Standard sizes for the panel, merged into any existing override.
    public static func planEnable(target: HiDPIOverrideTarget, modes: [DisplayMode]) throws -> HiDPIOverridePlan {
        guard let native = nativePixelSize(of: modes) else {
            throw HiDPIOverrideError.failed("cannot determine the native resolution of the display")
        }
        return try planInstall(target: target, adding: presets(nativePixelWidth: native.width, nativePixelHeight: native.height))
    }

    /// Installs `adding` on top of whatever override exists for the model.
    public static func planInstall(target: HiDPIOverrideTarget, adding: [LogicalResolution]) throws -> HiDPIOverridePlan {
        try validate(target)
        if let bad = adding.first(where: { !$0.isValid }) {
            throw HiDPIOverrideError.invalidResolution(bad.description)
        }
        let existing = try readPlist(at: target.fileURL)
        let plistData = try makePlist(existing: existing, adding: adding, target: target)
        let entries = (try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])?[resolutionsKey] as? [Data] ?? []
        let final = decode(entries: entries)
        let before = Set(decode(entries: existing?[resolutionsKey] as? [Data] ?? []))
        return HiDPIOverridePlan(
            action: .install,
            target: target,
            resolutions: final,
            added: final.filter { !before.contains($0) },
            plistXML: String(decoding: plistData, as: UTF8.self),
            script: installScript(target: target, plist: plistData)
        )
    }

    public static func planRemove(target: HiDPIOverrideTarget) throws -> HiDPIOverridePlan {
        try validate(target)
        return HiDPIOverridePlan(action: .remove, target: target, resolutions: [], added: [], plistXML: nil, script: removeScript(target: target))
    }

    public static var defaultBackupDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DisplayGuard/override-backups")
    }

    /// Runs the plan. An existing override is first copied, byte for byte and with
    /// user rights only, to the backup directory; if that copy fails nothing runs.
    /// Returns the backup file, if one was made.
    @discardableResult
    public static func execute(
        _ plan: HiDPIOverridePlan,
        runner: PrivilegedRunner = AdministratorScriptRunner(),
        backupDirectory: URL = HiDPIOverride.defaultBackupDirectory,
        now: Date = Date()
    ) throws -> URL? {
        let backup = try backUp(plan.target, to: backupDirectory, now: now)
        try runner.run(script: plan.script)
        return backup
    }

    /// `DisplayVendorID-<v>-DisplayProductID-<p>-<ISO 8601 basic UTC>.plist`; nil when
    /// there is no override to save.
    static func backUp(_ target: HiDPIOverrideTarget, to directory: URL, now: Date) throws -> URL? {
        guard FileManager.default.fileExists(atPath: target.fileURL.path) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime, .withTimeZone]
        formatter.timeZone = TimeZone(identifier: "UTC")
        let stamp = formatter.string(from: now)
        let url = directory.appendingPathComponent("DisplayVendorID-\(target.vendorHex)-DisplayProductID-\(target.productHex)-\(stamp).plist")
        do {
            let data = try Data(contentsOf: target.fileURL)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
        } catch {
            throw HiDPIOverrideError.failed("could not back up \(target.fileURL.path) to \(url.path): \(error.localizedDescription)")
        }
        return url
    }

    /// The new plist: every existing key and entry kept byte for byte, new sizes
    /// appended in the existing entry format, entries ordered largest first.
    static func makePlist(existing: [String: Any]?, adding: [LogicalResolution], target: HiDPIOverrideTarget) throws -> Data {
        var plist = existing ?? [:]
        plist["DisplayVendorID"] = plist["DisplayVendorID"] ?? Int(target.vendorID)
        plist["DisplayProductID"] = plist["DisplayProductID"] ?? Int(target.productID)

        let entries = plist[resolutionsKey] as? [Data] ?? []
        var byResolution: [LogicalResolution: Data] = [:]
        for entry in entries {
            guard let size = pixelSize(entry) else { continue }
            let key = LogicalResolution(width: size.width / 2, height: size.height / 2)
            if byResolution[key] == nil { byResolution[key] = entry }
        }
        // Match the existing format: 8-byte entries, or the first 16-byte entry's flags.
        let suffix = entries.first(where: { $0.count > 8 }).map { Data($0.dropFirst(8)) } ?? Data()
        for resolution in adding where byResolution[resolution] == nil {
            byResolution[resolution] = encode(resolution, suffix: suffix)
        }
        // Entries that are not valid sizes (odd pixels, malformed) are kept as they were, last.
        let unparsed = entries.filter { pixelSize($0) == nil }
        plist[resolutionsKey] = byResolution.keys.sorted().map { byResolution[$0]! } + unparsed

        do {
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        } catch {
            throw HiDPIOverrideError.failed("cannot encode plist: \(error.localizedDescription)")
        }
    }

    // MARK: Scripts (validated inputs only)

    static func validate(_ target: HiDPIOverrideTarget) throws {
        for hex in [target.vendorHex, target.productHex] {
            guard !hex.isEmpty, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                throw HiDPIOverrideError.invalidIdentifier(hex)
            }
        }
        guard isSafePath(target.root.path) else { throw HiDPIOverrideError.invalidIdentifier(target.root.path) }
    }

    /// Absolute path of plain characters: no quotes, spaces or shell metacharacters.
    static func isSafePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("..") && path.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "/-_.".contains($0))
        }
    }

    static func installScript(target: HiDPIOverrideTarget, plist: Data) -> String {
        let dir = target.directoryURL.path
        let name = "DisplayProductID-\(target.productHex)"
        let payload = plist.base64EncodedString()
        return [
            "set -eu",
            "dir='\(dir)'",
            "/bin/mkdir -p \"$dir\"",
            "tmp=$(/usr/bin/mktemp \"$dir/.\(name).XXXXXX\")",
            "trap '/bin/rm -f \"$tmp\"' EXIT",
            "/usr/bin/printf '%s' '\(payload)' | /usr/bin/base64 --decode -o \"$tmp\"",
            "/usr/bin/plutil -lint -s \"$tmp\"",
            "/usr/sbin/chown root:wheel \"$tmp\"",
            "/bin/chmod 644 \"$tmp\"",
            "/bin/mv -f \"$tmp\" \"$dir/\(name)\"",
            "trap - EXIT",
        ].joined(separator: "; ")
    }

    static func removeScript(target: HiDPIOverrideTarget) -> String {
        [
            "set -eu",
            "f='\(target.fileURL.path)'",
            // Only a regular file at exactly this path; never a directory or a symlink.
            "[ ! -f \"$f\" ] || [ -L \"$f\" ] || /bin/rm -f \"$f\"",
        ].joined(separator: "; ")
    }

    /// `do shell script "…" with administrator privileges`, with the script escaped
    /// for an AppleScript string literal.
    public static func appleScript(for script: String) -> String {
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\" with administrator privileges"
    }

    /// osascript reports a dismissed password prompt as error -128.
    static func error(fromOsascript message: String) -> HiDPIOverrideError {
        if message.contains("-128") || message.localizedCaseInsensitiveContains("user canceled") {
            return .cancelled
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(trimmed.isEmpty ? "osascript exited with an error" : trimmed)
    }
}
