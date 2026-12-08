import AppKit
import DisplayGuardCore
import Foundation

let version = "0.3.0"

let usage = """
display-guard \(version) — keep external displays at their HiDPI mode, refresh rate,
RGB full-range color and clean ColorSync gamma.

USAGE:
  display-guard status [--json] [--config <path>]
  display-guard init   [--force] [--config <path>] [--retrain-uuid <uuid>]...
  display-guard apply  [--retrain] [--uuid <uuid>]... [--dry-run] [--config <path>]
  display-guard daemon [--config <path>] [--verbose]

Default config: ~/.config/display-guard/config.json
"""

struct Options {
    var command = ""
    var flags = Set<String>()
    var values: [String: [String]] = [:]

    func value(_ name: String) -> String? { values[name]?.last }
    func has(_ flag: String) -> Bool { flags.contains(flag) }
}

func parse(_ args: [String]) throws -> Options {
    let valueOptions: [String: Set<String>] = [
        "status": ["--config"],
        "init": ["--config", "--retrain-uuid"],
        "apply": ["--config", "--uuid"],
        "daemon": ["--config"],
    ]
    let flagOptions: [String: Set<String>] = [
        "status": ["--json"],
        "init": ["--force"],
        "apply": ["--retrain", "--dry-run"],
        "daemon": ["--verbose"],
    ]
    var options = Options()
    guard let command = args.first else { throw DisplayGuardError.usage("missing command") }
    guard valueOptions[command] != nil else { throw DisplayGuardError.usage("unknown command '\(command)'") }
    options.command = command
    var i = 1
    while i < args.count {
        let arg = args[i]
        if valueOptions[command]!.contains(arg) {
            guard i + 1 < args.count else { throw DisplayGuardError.usage("\(arg) needs a value") }
            options.values[arg, default: []].append(args[i + 1])
            i += 2
        } else if flagOptions[command]!.contains(arg) {
            options.flags.insert(arg)
            i += 1
        } else {
            throw DisplayGuardError.usage("unknown option '\(arg)' for \(command)")
        }
    }
    return options
}

func configURL(_ options: Options) -> URL {
    guard let path = options.value("--config") else { return DisplayGuardConfig.defaultURL }
    return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
}

func normalizedUUIDs(_ raw: [String]) throws -> Set<String> {
    Set(try raw.map { value in
        guard UUID(uuidString: value) != nil else { throw DisplayGuardError.usage("'\(value)' is not a UUID") }
        return value.uppercased()
    })
}

// MARK: status

struct StatusEntry: Encodable {
    var uuid: String
    var displayID: UInt32
    var name: String?
    var active: Bool
    var width: Int?
    var height: Int?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var hidpi: Bool?
    var refreshRate: Double?
    var colorMode: String?
    var bitDepth: Int?
    var hdrMode: String?
    var colorTimingRefreshRate: Double?
    var configured: Bool
    var compliant: Bool?
}

func status(_ options: Options) throws -> Int32 {
    let backend = SystemDisplayBackend()
    let url = configURL(options)
    let config: DisplayGuardConfig?
    if FileManager.default.fileExists(atPath: url.path) {
        config = try DisplayGuardConfig.load(from: url)
    } else {
        config = nil
    }

    let entries: [StatusEntry] = backend.externalDisplays().map { display in
        let mode = backend.currentMode(of: display.displayID)
        let color = backend.currentColorMode(of: display.displayID)
        let target = config?.target(forUUID: display.uuid)
        var compliant: Bool?
        if let target {
            compliant = (mode.map { ModeMatcher.matches($0, target) } ?? false)
                && (color.map { ModeMatcher.colorMatches($0, target) } ?? false)
        }
        return StatusEntry(
            uuid: display.uuid, displayID: display.displayID, name: display.name, active: display.isActive,
            width: mode?.width, height: mode?.height, pixelWidth: mode?.pixelWidth, pixelHeight: mode?.pixelHeight,
            hidpi: mode?.isHiDPI, refreshRate: mode?.refreshRate,
            colorMode: color?.colorMode, bitDepth: color?.bitDepth, hdrMode: color?.hdrMode,
            colorTimingRefreshRate: color?.refreshRate,
            configured: target != nil, compliant: compliant
        )
    }

    if options.has("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(entries), as: UTF8.self))
        return 0
    }

    if entries.isEmpty {
        print("no external displays online")
        return 0
    }
    for e in entries {
        print("\(e.uuid)  id=\(e.displayID)  \(e.name ?? "unknown")\(e.active ? "" : "  (inactive)")")
        if let w = e.width, let h = e.height, let pw = e.pixelWidth, let ph = e.pixelHeight, let r = e.refreshRate {
            print("  mode:   \(w)x\(h) \(pw > w ? "HiDPI" : "1x") (pixels \(pw)x\(ph)) @ \(String(format: "%.2f", r))Hz")
        } else {
            print("  mode:   unavailable")
        }
        if let c = e.colorMode, let b = e.bitDepth, let hdr = e.hdrMode {
            print("  color:  \(c) \(b)-bit \(hdr)")
        } else {
            print("  color:  unavailable (CADisplay)")
        }
        if let target = config?.target(forUUID: e.uuid) {
            print("  target: \(target.summary)  -> \(e.compliant == true ? "compliant" : "MISMATCH")")
        } else {
            print("  target: not configured")
        }
    }
    return 0
}

// MARK: init

func initConfig(_ options: Options) throws -> Int32 {
    let url = configURL(options)
    if FileManager.default.fileExists(atPath: url.path) && !options.has("--force") {
        throw DisplayGuardError.usage("\(url.path) already exists (use --force to overwrite)")
    }
    let retrain = try normalizedUUIDs(options.values["--retrain-uuid"] ?? [])
    let backend = SystemDisplayBackend()
    let displays = backend.externalDisplays()
    if displays.isEmpty { throw DisplayGuardError.backend("no external displays online") }

    let online = Set(displays.map { $0.uuid.uppercased() })
    if let unknown = retrain.subtracting(online).first {
        throw DisplayGuardError.usage("--retrain-uuid \(unknown) is not an online external display")
    }

    var targets: [DisplayTarget] = []
    for display in displays {
        guard let mode = backend.currentMode(of: display.displayID) else {
            throw DisplayGuardError.backend("cannot read mode of display \(display.uuid)")
        }
        let rounded = mode.refreshRate.rounded()
        let refresh = abs(mode.refreshRate - rounded) < 0.1 ? rounded : mode.refreshRate
        guard refresh > 0 else { throw DisplayGuardError.backend("display \(display.uuid) reports refresh rate 0") }
        targets.append(DisplayTarget(
            uuid: display.uuid, name: display.name,
            width: mode.width, height: mode.height, hidpi: mode.isHiDPI, refreshRate: refresh,
            colorMode: "RGBFullRange", bitDepth: 8, hdrMode: "SDR", restoreGamma: true,
            retrainOnConnect: retrain.contains(display.uuid.uppercased())
        ))
    }
    let config = DisplayGuardConfig(displays: targets)
    try config.write(to: url)
    print("wrote \(url.path)")
    for t in targets {
        print("  \(t.uuid)  \(t.name ?? "")  \(t.summary)\(t.retrainOnConnect ? "  retrainOnConnect" : "")")
    }
    print("targets were taken from the current modes; edit the file if a display is not in its desired mode right now")
    return 0
}

// MARK: apply

func apply(_ options: Options) throws -> Int32 {
    let config = try DisplayGuardConfig.load(from: configURL(options))
    var filter: Set<String>?
    if let raw = options.values["--uuid"] {
        let wanted = try normalizedUUIDs(raw)
        if let unknown = wanted.first(where: { config.target(forUUID: $0) == nil }) {
            throw DisplayGuardError.usage("--uuid \(unknown) is not in the config")
        }
        filter = wanted
    }
    // --retrain only touches displays configured with retrainOnConnect.
    let selected = config.displays.filter { $0.retrainOnConnect && (filter?.contains($0.key) ?? true) }.map(\.key)
    let request = ReconcileRequest(
        uuidFilter: filter,
        retrainUUIDs: options.has("--retrain") ? Set(selected) : [],
        forceGammaRestore: options.has("--retrain"),
        dryRun: options.has("--dry-run")
    )
    let logger = StdoutLogger(verbose: true, timestamps: false)
    let report = Reconciler(backend: SystemDisplayBackend(), logger: logger).run(config: config, request: request)

    for uuid in report.offline {
        print("offline: \(uuid)")
    }
    for uuid in report.inactive {
        print("\(uuid): inactive (asleep?), skipped")
    }
    for outcome in report.outcomes {
        let state = !outcome.succeeded ? "FAILED: " + outcome.errors.joined(separator: "; ")
            : outcome.changed ? (request.dryRun ? "would change" : "fixed") : "already compliant"
        print("\(outcome.uuid): \(state)")
    }
    return report.succeeded ? 0 : 1
}

// MARK: daemon

var signalSources: [DispatchSourceSignal] = []

func daemon(_ options: Options) throws -> Never {
    let url = configURL(options)
    let config = try DisplayGuardConfig.load(from: url)
    let logger = RingLogger(forward: StdoutLogger(verbose: options.has("--verbose")))
    guard let lock = InstanceLock.acquire() else {
        let holder = InstanceLock.holderPID().map { " (pid \($0))" } ?? ""
        throw DisplayGuardError.backend("another display-guard guard is already running\(holder): the menu bar app or a daemon")
    }
    logger.info("display-guard \(version) daemon starting, config \(url.path), \(config.displays.count) display(s), retries \(config.sortedRetryDelays), guard \(config.guardEnabled ? "on" : "paused")")

    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let engine = DisplayGuardEngine.live(config: config, configURL: url, logger: logger)
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler {
            logger.info("received \(sig == SIGTERM ? "SIGTERM" : "SIGINT"), shutting down")
            engine.stop()
            withExtendedLifetime(lock) { exit(0) }
        }
        source.resume()
        signalSources.append(source)
    }
    engine.start()
    app.run()
    exit(0)
}

// MARK: entry

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || ["-h", "--help", "help"].contains(arguments[0]) {
    print(usage)
    exit(arguments.isEmpty ? 2 : 0)
}
if ["-V", "--version", "version"].contains(arguments[0]) {
    print(version)
    exit(0)
}

do {
    let options = try parse(arguments)
    let code: Int32
    switch options.command {
    case "status": code = try status(options)
    case "init": code = try initConfig(options)
    case "apply": code = try apply(options)
    case "daemon": try daemon(options)
    default: code = 2
    }
    exit(code)
} catch let error as DisplayGuardError {
    FileHandle.standardError.write(Data("display-guard: \(error)\n".utf8))
    if case .usage = error {
        FileHandle.standardError.write(Data("\n\(usage)\n".utf8))
        exit(2)
    }
    exit(1)
} catch {
    FileHandle.standardError.write(Data("display-guard: \(error)\n".utf8))
    exit(1)
}
