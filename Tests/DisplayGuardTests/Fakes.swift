import CoreGraphics
import DisplayGuardCore
import Foundation

enum Fixture {
    static let directUUID = "00000000-0000-0000-0000-00000000A175"
    static let adapterUUID = "00000000-0000-0000-0000-000000000505"

    static let hidpi75 = DisplayMode(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 75, ioModeID: 212)
    static let native75 = DisplayMode(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 75, ioModeID: 202)
    static let native60 = DisplayMode(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60, ioModeID: 203)
    static let hidpi720 = DisplayMode(width: 1280, height: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 75, ioModeID: 18)
    static let modes = [hidpi720, native75, native60, hidpi75]
    /// The #11 state: CG stopped listing 5120x2880@75; only the CGS table has it.
    static let hiddenHidpi75 = DisplayMode(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 75, ioModeID: 212, isHidden: true)
    static let scaled2544 = DisplayMode(width: 2544, height: 1431, pixelWidth: 5088, pixelHeight: 2862, refreshRate: 75, ioModeID: 200)

    static let rgb75 = ColorMode(id: 1, width: 2560, height: 1440, refreshRate: 74.97, bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR")
    static let ycbcr75 = ColorMode(id: 2, width: 2560, height: 1440, refreshRate: 74.97, bitDepth: 8, colorMode: "YCbCr444LimitedRange", hdrMode: "SDR")
    static let hdr75 = ColorMode(id: 3, width: 2560, height: 1440, refreshRate: 74.97, bitDepth: 12, colorMode: "HDR10_422LimitedRange", hdrMode: "HDR10")
    static let rgb60 = ColorMode(id: 4, width: 2560, height: 1440, refreshRate: 59.95, bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR")
    static let ycbcr60 = ColorMode(id: 5, width: 2560, height: 1440, refreshRate: 59.95, bitDepth: 8, colorMode: "YCbCr444LimitedRange", hdrMode: "SDR")
    static let colorModes = [hdr75, ycbcr75, rgb75, ycbcr60, rgb60]
    /// What CADisplay reports for a moment while the link comes up.
    static let notReady = ColorMode(id: 0, width: 0, height: 0, refreshRate: 0, bitDepth: 8, colorMode: "auto", hdrMode: "SDR")

    static func target(_ uuid: String = directUUID, retrain: Bool = false, restoreGamma: Bool = true) -> DisplayTarget {
        DisplayTarget(uuid: uuid, name: uuid == directUUID ? "direct" : "adapter", width: 2560, height: 1440, hidpi: true, refreshRate: 75, restoreGamma: restoreGamma, retrainOnConnect: retrain)
    }

    static func config(_ targets: [DisplayTarget]) -> DisplayGuardConfig {
        DisplayGuardConfig(retryDelaysSeconds: [1.5, 4.0, 8.0], displays: targets)
    }
}

/// In-memory displays. Records every mutating call in order.
final class FakeBackend: DisplayBackend {
    struct State {
        var display: ExternalDisplay
        var mode: DisplayMode
        var modes: [DisplayMode]
        var color: ColorMode
        var colorModes: [ColorMode]
    }

    var states: [UInt32: State] = [:]
    var calls: [String] = []
    var gammaRestores = 0
    /// Simulates macOS dropping the link to this encoding after every CG mode switch.
    var colorAfterModeChange: String?
    /// Simulates CADisplay accepting the call but never applying it.
    var ignoreColorSets = false
    /// Mode-change events the system would emit for our own calls.
    var emittedEvents: [UInt32] = []

    func add(_ id: UInt32, uuid: String, mode: DisplayMode = Fixture.hidpi75, color: ColorMode = Fixture.rgb75, active: Bool = true) {
        states[id] = State(
            display: ExternalDisplay(displayID: id, uuid: uuid, name: "Fake \(id)", isActive: active),
            mode: mode, modes: Fixture.modes, color: color, colorModes: Fixture.colorModes
        )
    }

    var setCalls: [String] { calls.filter { $0.hasPrefix("setMode") || $0.hasPrefix("setColor") } }

    func externalDisplays() -> [ExternalDisplay] {
        states.keys.sorted().compactMap { states[$0]?.display }
    }

    func uuid(for displayID: UInt32) -> String? { states[displayID]?.display.uuid }

    func currentMode(of displayID: UInt32) -> DisplayMode? { states[displayID]?.mode }

    func availableModes(of displayID: UInt32) -> [DisplayMode] { states[displayID]?.modes ?? [] }

    func setMode(_ mode: DisplayMode, on displayID: UInt32) throws {
        guard var s = states[displayID] else { throw DisplayGuardError.backend("no display") }
        guard s.modes.contains(mode) else { throw DisplayGuardError.backend("mode not offered") }
        calls.append("setMode \(displayID) \(mode.pixelWidth)x\(mode.pixelHeight)@\(Int(mode.refreshRate))\(mode.isHidden ? " hidden" : "")")
        s.mode = mode
        // The link timing follows the new refresh rate; the encoding may be reset.
        let encoding = colorAfterModeChange ?? s.color.colorMode
        if let next = s.colorModes.first(where: {
            $0.colorMode == encoding && abs($0.refreshRate - mode.refreshRate) < 1
        }) {
            s.color = next
        }
        states[displayID] = s
        emittedEvents.append(displayID)
    }

    func currentColorMode(of displayID: UInt32) -> ColorMode? { states[displayID]?.color }

    func availableColorModes(of displayID: UInt32) -> [ColorMode] { states[displayID]?.colorModes ?? [] }

    func setColorMode(_ mode: ColorMode, on displayID: UInt32) throws {
        calls.append("setColor \(displayID) \(mode.colorMode)@\(Int(mode.refreshRate.rounded()))")
        if !ignoreColorSets { states[displayID]?.color = mode }
        emittedEvents.append(displayID)
    }

    func restoreColorSyncSettings() {
        gammaRestores += 1
        calls.append("restoreGamma")
    }

    func sleep(_ seconds: Double) {}
}

/// Holds passes until the test runs them (simulates the background queue).
final class DeferredExecutor: PassExecutor {
    private var queued: [(() -> ReconcileReport, (ReconcileReport) -> Void)] = []

    var count: Int { queued.count }

    func execute(_ work: @escaping () -> ReconcileReport, completion: @escaping (ReconcileReport) -> Void) {
        queued.append((work, completion))
    }

    func runAll() {
        while !queued.isEmpty {
            let (work, completion) = queued.removeFirst()
            completion(work())
        }
    }
}

final class FakeEventSource: DisplayEventSource {
    private var reconfigure: ((UInt32, CGDisplayChangeSummaryFlags) -> Void)?
    private var wake: ((String) -> Void)?
    private(set) var started = false

    func start(onReconfigure: @escaping (UInt32, CGDisplayChangeSummaryFlags) -> Void, onWake: @escaping (String) -> Void) {
        reconfigure = onReconfigure
        wake = onWake
        started = true
    }

    func stop() { started = false }

    func fire(_ id: UInt32, _ flags: CGDisplayChangeSummaryFlags) { reconfigure?(id, flags) }
    func fireWake() { wake?("system wake") }
}

/// Manual clock: tasks run only when the test advances time.
final class FakeScheduler: Scheduler {
    final class Task: Cancellable {
        let time: Double
        let seq: Int
        let work: () -> Void
        var cancelled = false
        init(time: Double, seq: Int, work: @escaping () -> Void) {
            self.time = time
            self.seq = seq
            self.work = work
        }
        func cancel() { cancelled = true }
    }

    var now: Double = 0
    private var tasks: [Task] = []
    private var seq = 0

    var pendingTimes: [Double] { tasks.filter { !$0.cancelled }.map(\.time).sorted() }

    @discardableResult
    func schedule(after seconds: Double, _ work: @escaping () -> Void) -> Cancellable {
        seq += 1
        let task = Task(time: now + seconds, seq: seq, work: work)
        tasks.append(task)
        return task
    }

    /// Runs due tasks in time order. `onTask` runs after each task (used to feed
    /// the system's echo events back in).
    func advance(to time: Double, onTask: (() -> Void)? = nil) {
        while let next = tasks.filter({ !$0.cancelled && $0.time <= time }).min(by: { ($0.time, $0.seq) < ($1.time, $1.seq) }) {
            tasks.removeAll { $0 === next }
            now = next.time
            next.work()
            onTask?()
        }
        now = time
    }
}
