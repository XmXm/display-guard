import AppKit
import DisplayGuardCore
import SwiftUI

/// Renders the panel and the Settings window into PNGs by drawing our own view
/// hierarchy offscreen: no Screen Recording permission, no display changes.
/// All images use a fixed in-memory sample (one compliant display, one stuck in
/// YCbCr, one configured display offline) so the result is reproducible.
@MainActor
enum PanelSnapshot {
    static func render(to directory: URL) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let models = Dictionary(uniqueKeysWithValues: [AppLanguage.en, .zhHans, .ja].map { language in
            (language, AppModel(engine: SampleBackend.engine(language: language), hidpiStatus: SampleBackend.hidpiStatus, hidpiRunner: SampleBackend.ReadOnlyRunner()))
        })
        let jobs: [(String, AppLanguage, NSAppearance.Name, Bool)] = [
            ("panel-en-light", .en, .aqua, false),
            ("panel-zh-light", .zhHans, .aqua, false),
            ("panel-ja-light", .ja, .aqua, false),
            ("panel-en-dark", .en, .darkAqua, false),
            ("settings-en-light", .en, .aqua, true),
            ("settings-zh-light", .zhHans, .aqua, true),
            ("settings-dark", .en, .darkAqua, true),
        ]
        for (name, language, appearance, settings) in jobs {
            guard let model = models[language] else { continue }
            let view: AnyView = settings
                ? AnyView(SettingsView(model: model).frame(height: 1050))
                : AnyView(PanelView(model: model, logsInitiallyExpanded: true))
            write(view, appearance: appearance, to: directory.appendingPathComponent("\(name).png"))
        }
    }

    private static func write(_ view: AnyView, appearance: NSAppearance.Name, to file: URL) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: appearance)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
        print(file.path)
    }
}

/// Read-only, in-memory displays for the snapshot sample.
private final class SampleBackend: DisplayBackend {
    static let compliantUUID = "00000000-0000-0000-0000-00000000A175"
    static let ycbcrUUID = "00000000-0000-0000-0000-000000000505"
    static let offlineUUID = "00000000-0000-0000-0000-00000000C0DE"

    static func engine(language: AppLanguage) -> DisplayGuardEngine {
        let targets = [
            DisplayTarget(uuid: compliantUUID, name: "DELL S2721DS (1)", width: 2560, height: 1440, hidpi: true, refreshRate: 75),
            DisplayTarget(uuid: ycbcrUUID, name: "DELL S2721DS (2)", width: 2560, height: 1440, hidpi: true, refreshRate: 75, retrainOnConnect: true),
            DisplayTarget(uuid: offlineUUID, name: "LG UltraFine", width: 2560, height: 1440, hidpi: true, refreshRate: 60, restoreGamma: false),
        ]
        let logger = RingLogger()
        logger.info("[sample] startup: steady (2 ok, 1 offline, 0 inactive)")
        logger.warn("[sample] DELL S2721DS (2): encoding is YCbCr444LimitedRange")
        return DisplayGuardEngine(
            config: DisplayGuardConfig(language: language, displays: targets),
            // Shown as "~/.config/display-guard/config.json". The sample engine is never
            // started and the snapshot never edits, so nothing is read or written there.
            configURL: DisplayGuardConfig.defaultURL,
            backend: SampleBackend(), logger: logger,
            scheduler: MainQueueScheduler(), executor: InlineExecutor(), eventSource: nil
        )
    }

    struct ReadOnlyRunner: PrivilegedRunner {
        func run(script: String) throws { throw HiDPIOverrideError.failed("sample is read-only") }
    }

    /// Display 1's model has an override with 81 sizes; display 2's has none.
    static func hidpiStatus(_ display: ExternalDisplay) -> HiDPIOverrideStatus? {
        let target = HiDPIOverrideTarget(vendorID: 0x1234, productID: display.displayID == 1 ? 0xABCD : 0xABCE)
        guard display.displayID == 1 else { return HiDPIOverrideStatus(target: target, installed: false, entryCount: 0, resolutions: []) }
        let sizes: [LogicalResolution] = (0...80).map { (step: Int) -> LogicalResolution in
            let mode = denseHiDPIMode(step: step)
            return LogicalResolution(width: mode.width, height: mode.height)
        }
        return HiDPIOverrideStatus(target: target, installed: true, entryCount: sizes.count, resolutions: sizes)
    }

    /// Like a 2560×1440 panel with a dense override: HiDPI every 16 pt at 75 Hz
    /// (plus a hidden 60 Hz twin of the native size) and a few 1x modes.
    /// Step 0 is 2560×1440 (5120×2880 backing); each step is 16×9 pt smaller.
    /// Kept as separate typed lets so older compilers type-check it quickly.
    static func denseHiDPIMode(step: Int) -> DisplayMode {
        let width: Int = 2560 - 16 * step
        let height: Int = 1440 - 9 * step
        let id: Int32 = Int32(212 - step)
        return DisplayMode(width: width, height: height, pixelWidth: 2 * width, pixelHeight: 2 * height, refreshRate: 75, ioModeID: id)
    }

    private let modes: [DisplayMode] = {
        var modes: [DisplayMode] = (0...80).map { (step: Int) -> DisplayMode in denseHiDPIMode(step: step) }
        modes.append(DisplayMode(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, ioModeID: 213, isHidden: true))
        modes += [
            DisplayMode(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 75, ioModeID: 1202),
            DisplayMode(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60, ioModeID: 1203),
            DisplayMode(width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60, ioModeID: 1100),
            DisplayMode(width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refreshRate: 60, ioModeID: 1020),
        ]
        return modes
    }()
    private let rgb = ColorMode(id: 1, width: 2560, height: 1440, refreshRate: 74.97, bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR")
    private let ycbcr = ColorMode(id: 2, width: 2560, height: 1440, refreshRate: 74.97, bitDepth: 8, colorMode: "YCbCr444LimitedRange", hdrMode: "SDR")

    func externalDisplays() -> [ExternalDisplay] {
        [
            ExternalDisplay(displayID: 1, uuid: Self.compliantUUID, name: "DELL S2721DS (1)"),
            ExternalDisplay(displayID: 2, uuid: Self.ycbcrUUID, name: "DELL S2721DS (2)"),
        ]
    }

    func uuid(for displayID: UInt32) -> String? { externalDisplays().first { $0.displayID == displayID }?.uuid }
    func currentMode(of displayID: UInt32) -> DisplayMode? { modes[0] }
    func availableModes(of displayID: UInt32) -> [DisplayMode] { modes }
    func setMode(_ mode: DisplayMode, on displayID: UInt32) throws { throw DisplayGuardError.backend("sample is read-only") }
    func currentColorMode(of displayID: UInt32) -> ColorMode? { displayID == 1 ? rgb : ycbcr }
    func availableColorModes(of displayID: UInt32) -> [ColorMode] { [rgb, ycbcr] }
    func setColorMode(_ mode: ColorMode, on displayID: UInt32) throws { throw DisplayGuardError.backend("sample is read-only") }
    func restoreColorSyncSettings() {}
    func sleep(_ seconds: Double) {}
}
