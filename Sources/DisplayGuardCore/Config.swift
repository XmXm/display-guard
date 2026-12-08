import Foundation

public enum DisplayGuardError: Error, CustomStringConvertible, Equatable {
    case config(String)
    case usage(String)
    case backend(String)

    public var description: String {
        switch self {
        case .config(let message): return "config error: \(message)"
        case .usage(let message): return "usage error: \(message)"
        case .backend(let message): return "display error: \(message)"
        }
    }
}

/// Desired state for one external display, keyed by its CoreGraphics UUID.
public struct DisplayTarget: Codable, Equatable {
    public var uuid: String
    public var name: String?
    public var width: Int
    public var height: Int
    public var hidpi: Bool
    public var refreshRate: Double
    public var colorMode: String
    public var bitDepth: Int
    public var hdrMode: String
    public var restoreGamma: Bool
    public var retrainOnConnect: Bool

    public init(
        uuid: String,
        name: String? = nil,
        width: Int,
        height: Int,
        hidpi: Bool,
        refreshRate: Double,
        colorMode: String = "RGBFullRange",
        bitDepth: Int = 8,
        hdrMode: String = "SDR",
        restoreGamma: Bool = true,
        retrainOnConnect: Bool = false
    ) {
        self.uuid = uuid
        self.name = name
        self.width = width
        self.height = height
        self.hidpi = hidpi
        self.refreshRate = refreshRate
        self.colorMode = colorMode
        self.bitDepth = bitDepth
        self.hdrMode = hdrMode
        self.restoreGamma = restoreGamma
        self.retrainOnConnect = retrainOnConnect
    }

    enum CodingKeys: String, CodingKey {
        case uuid, name, width, height, hidpi, refreshRate, colorMode, bitDepth, hdrMode, restoreGamma, retrainOnConnect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            uuid: try c.decode(String.self, forKey: .uuid),
            name: try c.decodeIfPresent(String.self, forKey: .name),
            width: try c.decode(Int.self, forKey: .width),
            height: try c.decode(Int.self, forKey: .height),
            hidpi: try c.decode(Bool.self, forKey: .hidpi),
            refreshRate: try c.decode(Double.self, forKey: .refreshRate),
            colorMode: try c.decodeIfPresent(String.self, forKey: .colorMode) ?? "RGBFullRange",
            bitDepth: try c.decodeIfPresent(Int.self, forKey: .bitDepth) ?? 8,
            hdrMode: try c.decodeIfPresent(String.self, forKey: .hdrMode) ?? "SDR",
            restoreGamma: try c.decodeIfPresent(Bool.self, forKey: .restoreGamma) ?? true,
            retrainOnConnect: try c.decodeIfPresent(Bool.self, forKey: .retrainOnConnect) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(uuid, forKey: .uuid)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(hidpi, forKey: .hidpi)
        try c.encode(refreshRate, forKey: .refreshRate)
        try c.encode(colorMode, forKey: .colorMode)
        try c.encode(bitDepth, forKey: .bitDepth)
        try c.encode(hdrMode, forKey: .hdrMode)
        try c.encode(restoreGamma, forKey: .restoreGamma)
        try c.encode(retrainOnConnect, forKey: .retrainOnConnect)
    }

    /// Normalized key used for all UUID comparisons.
    public var key: String { uuid.uppercased() }

    public var summary: String {
        let rate = refreshRate == refreshRate.rounded() ? String(Int(refreshRate)) : String(format: "%.2f", refreshRate)
        return "\(width)x\(height) \(hidpi ? "HiDPI" : "1x") @\(rate)Hz \(colorMode) \(bitDepth)-bit \(hdrMode)"
    }
}

/// UI language preference stored in the config.
public enum AppLanguage: String, Codable, CaseIterable {
    case system
    case en
    case zhHans = "zh-Hans"
    case ja

    /// Explicit choices win; `system` takes the first preferred language with a
    /// supported prefix (zh, ja, en) and falls back to English.
    public func resolve(preferredLanguages: [String]) -> ResolvedLanguage {
        switch self {
        case .en: return .en
        case .zhHans: return .zhHans
        case .ja: return .ja
        case .system:
            for identifier in preferredLanguages {
                let code = identifier.lowercased()
                if code.hasPrefix("zh") { return .zhHans }
                if code.hasPrefix("ja") { return .ja }
                if code.hasPrefix("en") { return .en }
            }
            return .en
        }
    }
}

public enum ResolvedLanguage: String, CaseIterable {
    case en
    case zhHans = "zh-Hans"
    case ja
}

public struct DisplayGuardConfig: Codable, Equatable {
    public static let defaultRetryDelays: [Double] = [1.5, 4.0, 8.0]

    /// false = paused: no automatic passes (manual apply still works).
    public var guardEnabled: Bool
    public var language: AppLanguage
    public var retryDelaysSeconds: [Double]
    public var displays: [DisplayTarget]

    public init(
        guardEnabled: Bool = true,
        language: AppLanguage = .system,
        retryDelaysSeconds: [Double] = DisplayGuardConfig.defaultRetryDelays,
        displays: [DisplayTarget]
    ) {
        self.guardEnabled = guardEnabled
        self.language = language
        self.retryDelaysSeconds = retryDelaysSeconds
        self.displays = displays
    }

    enum CodingKeys: String, CodingKey { case guardEnabled, language, retryDelaysSeconds, displays }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            guardEnabled: try c.decodeIfPresent(Bool.self, forKey: .guardEnabled) ?? true,
            language: try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system,
            retryDelaysSeconds: try c.decodeIfPresent([Double].self, forKey: .retryDelaysSeconds) ?? Self.defaultRetryDelays,
            displays: try c.decodeIfPresent([DisplayTarget].self, forKey: .displays) ?? []
        )
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/display-guard/config.json")
    }

    public func target(forUUID uuid: String) -> DisplayTarget? {
        let key = uuid.uppercased()
        return displays.first { $0.key == key }
    }

    /// Replaces the target with the same UUID, or appends it.
    public mutating func upsert(_ target: DisplayTarget) {
        if let index = displays.firstIndex(where: { $0.key == target.key }) {
            displays[index] = target
        } else {
            displays.append(target)
        }
    }

    /// Retry delays sorted ascending; validation guarantees at least one entry.
    public var sortedRetryDelays: [Double] { retryDelaysSeconds.sorted() }

    public func validate() throws {
        if retryDelaysSeconds.isEmpty {
            throw DisplayGuardError.config("retryDelaysSeconds must not be empty")
        }
        if let bad = retryDelaysSeconds.first(where: { !$0.isFinite || $0 < 0 || $0 > 600 }) {
            throw DisplayGuardError.config("retryDelaysSeconds entry \(bad) must be within 0...600")
        }
        var seen = Set<String>()
        for d in displays {
            if UUID(uuidString: d.uuid) == nil {
                throw DisplayGuardError.config("display uuid '\(d.uuid)' is not a valid UUID")
            }
            if !seen.insert(d.key).inserted {
                throw DisplayGuardError.config("duplicate display uuid \(d.uuid)")
            }
            if d.width <= 0 || d.height <= 0 {
                throw DisplayGuardError.config("display \(d.uuid): width/height must be positive")
            }
            if !(d.refreshRate > 0 && d.refreshRate.isFinite) {
                throw DisplayGuardError.config("display \(d.uuid): refreshRate must be positive")
            }
            if d.bitDepth <= 0 {
                throw DisplayGuardError.config("display \(d.uuid): bitDepth must be positive")
            }
            if d.colorMode.isEmpty || d.hdrMode.isEmpty {
                throw DisplayGuardError.config("display \(d.uuid): colorMode/hdrMode must not be empty")
            }
        }
    }

    public static func decode(_ data: Data) throws -> DisplayGuardConfig {
        let config: DisplayGuardConfig
        do {
            config = try JSONDecoder().decode(DisplayGuardConfig.self, from: data)
        } catch let error as DecodingError {
            throw DisplayGuardError.config(Self.describe(error))
        }
        try config.validate()
        return config
    }

    public static func load(from url: URL) throws -> DisplayGuardConfig {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DisplayGuardError.config("cannot read \(url.path): \(error.localizedDescription)")
        }
        return try decode(data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public func write(to url: URL) throws {
        try validate()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded().write(to: url, options: .atomic)
    }

    private static func describe(_ error: DecodingError) -> String {
        func path(_ ctx: DecodingError.Context) -> String {
            ctx.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        }
        switch error {
        case .keyNotFound(let key, let ctx): return "missing key '\(key.stringValue)' at \(path(ctx).isEmpty ? "root" : path(ctx))"
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx): return "invalid value at \(path(ctx)): \(ctx.debugDescription)"
        case .dataCorrupted(let ctx): return "invalid JSON: \(ctx.debugDescription)"
        @unknown default: return "\(error)"
        }
    }
}
