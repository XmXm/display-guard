import AppKit
import DisplayGuardCore
import Foundation

let version = "0.4.0"

let usage = """
display-guard \(version) — keep external displays at their HiDPI mode, refresh rate,
RGB full-range color and clean ColorSync gamma.

USAGE:
  display-guard status [--json] [--config <path>]
  display-guard init   [--force] [--config <path>] [--retrain-uuid <uuid>]...
  display-guard apply  [--retrain] [--uuid <uuid>]... [--dry-run] [--config <path>]
  display-guard daemon [--config <path>] [--verbose]
  display-guard hidpi status  [--json] [--uuid <uuid>]
  display-guard hidpi enable  [--uuid <uuid>] [--dry-run]
  display-guard hidpi add <WxH> [--uuid <uuid>] [--dry-run]
  display-guard hidpi disable [--uuid <uuid>] [--dry-run]

hidpi edits the system HiDPI override for the display model in
/Library/Displays/Contents/Resources/Overrides (asks for an administrator
password; reconnect the display or sign out for macOS to load the change).

Default config: ~/.config/display-guard/config.json
"""

struct Options {
    var command = ""
    var flags = Set<String>()
    var values: [String: [String]] = [:]
    var positionals: [String] = []

    func value(_ name: String) -> String? { values[name]?.last }
    func has(_ flag: String) -> Bool { flags.contains(flag) }
}

func parse(_ args: [String]) throws -> Options {
    let valueOptions: [String: Set<String>] = [
        "status": ["--config"],
        "init": ["--config", "--retrain-uuid"],
        "apply": ["--config", "--uuid"],
        "daemon": ["--config"],
        "hidpi": ["--uuid"],
    ]
    let flagOptions: [String: Set<String>] = [
        "status": ["--json"],
        "init": ["--force"],
        "apply": ["--retrain", "--dry-run"],
        "daemon": ["--verbose"],
        "hidpi": ["--json", "--dry-run"],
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
        } else if command == "hidpi" && !arg.hasPrefix("--") {
            options.positionals.append(arg)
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

// MARK: hidpi

struct HiDPIStatusEntry: Encodable {
    var uuid: String
    var displayID: UInt32
    var name: String?
    var vendor: String
    var product: String
    var path: String
    var installed: Bool
    var entryCount: Int
    var resolutions: [String]
}

func hidpi(_ options: Options) throws -> Int32 {
    guard let sub = options.positionals.first else { throw DisplayGuardError.usage("hidpi needs status, enable, add or disable") }
    let backend = SystemDisplayBackend()
    var displays = backend.externalDisplays()
    if let raw = options.values["--uuid"] {
        let wanted = try normalizedUUIDs(raw)
        displays = displays.filter { wanted.contains($0.uuid.uppercased()) }
        if displays.isEmpty { throw DisplayGuardError.usage("--uuid matches no online external display") }
    }
    if displays.isEmpty { throw DisplayGuardError.backend("no external displays online") }
    let targets: [(ExternalDisplay, HiDPIOverrideTarget)] = displays.compactMap { display in
        HiDPIOverrideTarget.forDisplay(display.displayID).map { (display, $0) }
    }

    switch sub {
    case "status":
        guard options.positionals.count == 1 else { throw DisplayGuardError.usage("hidpi status takes no arguments") }
        let entries = try targets.map { display, target -> HiDPIStatusEntry in
            let status = try HiDPIOverride.status(for: target)
            return HiDPIStatusEntry(
                uuid: display.uuid, displayID: display.displayID, name: display.name,
                vendor: target.vendorHex, product: target.productHex, path: target.fileURL.path,
                installed: status.installed, entryCount: status.entryCount,
                resolutions: status.resolutions.map { "\($0.width)x\($0.height)" }
            )
        }
        if options.has("--json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(entries), as: UTF8.self))
            return 0
        }
        for e in entries {
            print("\(e.uuid)  id=\(e.displayID)  \(e.name ?? "unknown")  vendor \(e.vendor) product \(e.product)")
            print("  path:     \(e.path)")
            if e.installed {
                let sizes = e.resolutions.count > 6 ? "\(e.resolutions.prefix(3).joined(separator: ", ")) … \(e.resolutions.suffix(2).joined(separator: ", "))"
                    : e.resolutions.joined(separator: ", ")
                print("  override: installed, \(e.entryCount) entries, \(e.resolutions.count) HiDPI sizes (\(sizes))")
            } else {
                print("  override: not installed")
            }
        }
        return 0

    case "enable", "add", "disable":
        var custom: LogicalResolution?
        if sub == "add" {
            guard options.positionals.count == 2 else { throw DisplayGuardError.usage("hidpi add needs one WxH, e.g. 2240x1260") }
            do {
                custom = try LogicalResolution.parse(options.positionals[1])
            } catch {
                throw DisplayGuardError.usage("\(error)")
            }
        } else if options.positionals.count != 1 {
            throw DisplayGuardError.usage("hidpi \(sub) takes no arguments")
        }
        // Displays of the same model share one override file: plan each file once.
        var seen = Set<HiDPIOverrideTarget>()
        var changed = false
        for (display, target) in targets where seen.insert(target).inserted {
            let status = try HiDPIOverride.status(for: target)
            let plan: HiDPIOverridePlan
            switch sub {
            case "disable":
                guard status.installed else {
                    print("\(target.fileURL.path): no override installed, nothing to remove")
                    continue
                }
                plan = try HiDPIOverride.planRemove(target: target)
            case "add":
                plan = try HiDPIOverride.planInstall(target: target, adding: [custom!])
            default:
                plan = try HiDPIOverride.planEnable(target: target, modes: backend.availableModes(of: display.displayID))
                if status.installed {
                    print("\(target.fileURL.path): override exists (\(status.resolutions.count) HiDPI sizes); standard sizes are merged in, existing entries kept")
                }
            }
            if plan.action == .install && plan.added.isEmpty {
                print("\(target.fileURL.path): already offers \(plan.resolutions.count) HiDPI sizes including the requested ones, nothing to do")
                continue
            }
            printPlan(plan, dryRun: options.has("--dry-run"))
            if options.has("--dry-run") { continue }
            do {
                if let backup = try HiDPIOverride.execute(plan) {
                    print("backup: \(backup.path)")
                }
                changed = true
                print("done: \(plan.action == .install ? "installed" : "removed") \(target.fileURL.path)")
            } catch HiDPIOverrideError.cancelled {
                print("cancelled: administrator authorization was not given")
                return 1
            }
        }
        if changed {
            print("Reconnect the display or sign out for macOS to load the updated HiDPI modes.")
        }
        return 0

    default:
        throw DisplayGuardError.usage("unknown hidpi command '\(sub)'")
    }
}

func printPlan(_ plan: HiDPIOverridePlan, dryRun: Bool) {
    let verb = plan.action == .install ? "install" : "remove"
    print("\(dryRun ? "dry-run: would " : "")\(verb) \(plan.target.fileURL.path)")
    if plan.action == .install {
        print("  HiDPI sizes: \(plan.resolutions.count) total, \(plan.added.count) new: \(plan.added.map(\.description).joined(separator: ", "))")
    }
    guard dryRun else { return }
    if let xml = plan.plistXML {
        print("  plist:")
        print(xml.split(separator: "\n").map { "    \($0)" }.joined(separator: "\n"))
    }
    let payload = plan.plistXML.map { Data($0.utf8).base64EncodedString() }
    let script = payload.map { plan.script.replacingOccurrences(of: $0, with: "<base64 plist, \($0.count) chars>") } ?? plan.script
    print("  script (run as root):")
    print("    " + script.replacingOccurrences(of: "; ", with: "\n    "))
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
    case "hidpi": code = try hidpi(options)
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
