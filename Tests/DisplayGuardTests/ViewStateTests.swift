@testable import DisplayGuardCore
import XCTest

final class ViewStateTests: XCTestCase {
    func testColorLabels() {
        XCTAssertEqual(ColorLabel.encoding("RGBFullRange"), "RGB Full")
        XCTAssertEqual(ColorLabel.encoding("RGBLimitedRange"), "RGB Limited")
        XCTAssertEqual(ColorLabel.encoding("YCbCr444LimitedRange"), "YCbCr 4:4:4 Limited")
        XCTAssertEqual(ColorLabel.encoding("YCbCr420LimitedRange"), "YCbCr 4:2:0 Limited")
        XCTAssertEqual(ColorLabel.encoding("HDR10_422LimitedRange"), "HDR10 4:2:2 Limited")
        XCTAssertEqual(ColorLabel.encoding("auto"), "auto")
        XCTAssertEqual(ColorLabel.label(Fixture.rgb75), "8-bit RGB Full")
        XCTAssertEqual(ColorLabel.label(Fixture.ycbcr75), "8-bit YCbCr 4:4:4 Limited")
        XCTAssertEqual(ColorLabel.label(Fixture.hdr75), "12-bit HDR10 4:2:2 Limited")
        XCTAssertEqual(ColorLabel.label(colorMode: "RGBFullRange", bitDepth: 10, hdrMode: "HDR10"), "10-bit RGB Full · HDR10")
    }

    func testFormats() {
        XCTAssertEqual(Format.refresh(75), "75")
        XCTAssertEqual(Format.refresh(74.97), "75")
        XCTAssertEqual(Format.refresh(59.94), "59.94")
        XCTAssertEqual(Format.resolution(Fixture.hidpi75), "2560×1440 · HiDPI · 75Hz")
        XCTAssertEqual(Format.resolution(Fixture.native60), "2560×1440 · 1x · 60Hz")
        XCTAssertEqual(Format.targetSummary(Fixture.target()), "2560×1440 HiDPI · 75Hz · 8-bit RGB Full")
    }

    func testRetryDelaysParseAndFormat() {
        XCTAssertEqual(RetryDelays.format([1.5, 4, 8]), "1.5, 4.0, 8.0")
        XCTAssertEqual(RetryDelays.format([0.25, 10]), "0.25, 10.0")
        XCTAssertEqual(RetryDelays.parse("1.5, 4.0, 8.0"), [1.5, 4, 8])
        XCTAssertEqual(RetryDelays.parse(" 8,1.5  4 "), [1.5, 4, 8], "sorted, whitespace tolerant")
        XCTAssertEqual(RetryDelays.parse("0; 600"), [0, 600])
        XCTAssertNil(RetryDelays.parse(""))
        XCTAssertNil(RetryDelays.parse("1.5, abc"))
        XCTAssertNil(RetryDelays.parse("-1"))
        XCTAssertNil(RetryDelays.parse("601"))
        XCTAssertNil(RetryDelays.parse("nan"))
    }

    private let odd = DisplayMode(width: 1280, height: 1024, pixelWidth: 1280, pixelHeight: 1024, refreshRate: 75, ioModeID: 25)
    private let low = DisplayMode(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 30, ioModeID: 30)
    private let hiddenDuplicate = DisplayMode(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 75, ioModeID: 999, isHidden: true)
    private let hidden60 = DisplayMode(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, ioModeID: 213, isHidden: true)
    private let unusable = DisplayMode(width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refreshRate: 60, ioModeID: 252, usableForDesktop: false)

    func testModeGroupingDefaultShowsCommonSameAspectModes() {
        let modes = Fixture.modes + [odd, low, hiddenDuplicate, hidden60, unusable]
        let groups = ModeGrouping.groups(modes: modes, current: Fixture.hidpi75, target: Fixture.target(), showAll: false)
        XCTAssertEqual(groups.map(\.kind), [.hidpi, .standard])
        XCTAssertEqual(groups[0].options.map(\.label), ["2560×1440 · 75Hz", "2560×1440 · 60Hz", "1280×720 · 75Hz"])
        XCTAssertEqual(groups[1].options.map(\.label), ["2560×1440 · 75Hz", "2560×1440 · 60Hz"])

        let top = groups[0].options[0]
        XCTAssertFalse(top.mode.isHidden, "public mode wins over a hidden duplicate")
        XCTAssertTrue(top.isCurrent)
        XCTAssertTrue(top.isTarget)
        XCTAssertTrue(groups[0].options[1].mode.isHidden, "hidden-only modes are offered")
    }

    func testModeGroupingShowAllAddsOddAspectAndLowRefresh() {
        let all = ModeGrouping.groups(modes: Fixture.modes + [odd, low, unusable], current: Fixture.hidpi75, target: nil, showAll: true)
        let labels = all.flatMap { $0.options.map(\.label) }
        XCTAssertTrue(labels.contains("1280×1024 · 75Hz"))
        XCTAssertTrue(labels.contains("2560×1440 · 30Hz"))
        XCTAssertFalse(labels.contains("1280×720 · 60Hz"), "unusable modes never listed")
    }

    func testModeGroupingAlwaysListsCurrentAndTarget() {
        var target = Fixture.target()
        target.width = 1280
        target.height = 1024
        target.hidpi = false
        let options = ModeGrouping.groups(modes: Fixture.modes + [odd, low], current: low, target: target, showAll: false).flatMap(\.options)
        XCTAssertTrue(options.contains { $0.mode == odd && $0.isTarget })
        XCTAssertTrue(options.contains { $0.mode == low && $0.isCurrent })
    }

    func testColorOptionsAtCurrentTiming() {
        let options = ColorOptions.options(current: Fixture.ycbcr75, modes: Fixture.colorModes, target: Fixture.target())
        XCTAssertEqual(options.map(\.label), ["8-bit RGB Full", "8-bit YCbCr 4:4:4 Limited", "12-bit HDR10 4:2:2 Limited"])
        XCTAssertTrue(options[0].isTarget)
        XCTAssertFalse(options[0].isCurrent)
        XCTAssertTrue(options[1].isCurrent)
        XCTAssertEqual(ColorOptions.options(current: nil, modes: Fixture.colorModes, target: nil), [])
    }

    private func snapshot(mode: DisplayMode? = Fixture.hidpi75, color: ColorMode? = Fixture.rgb75, target: DisplayTarget? = Fixture.target(), active: Bool = true) -> DisplaySnapshot {
        DisplaySnapshot(
            display: ExternalDisplay(displayID: 1, uuid: Fixture.directUUID, name: "DELL S2721DS", isActive: active),
            mode: mode, modes: Fixture.modes, color: color, colorModes: Fixture.colorModes, target: target
        )
    }

    func testCardStateCompliant() {
        let card = DisplayCardState.make(snapshot(), showAllModes: false)
        XCTAssertEqual(card.health, .compliant)
        XCTAssertEqual(card.name, "direct")
        XCTAssertEqual(card.uuidSuffix, "A175")
        XCTAssertEqual(card.modeTitle, "2560×1440 · HiDPI · 75Hz")
        XCTAssertEqual(card.colorTitle, "8-bit RGB Full")
        XCTAssertTrue(card.isConfigured)
    }

    func testCardStateReportsStructuredDeviations() {
        let card = DisplayCardState.make(snapshot(mode: Fixture.native60, color: Fixture.ycbcr60), showAllModes: false)
        XCTAssertEqual(card.health, .mismatch([
            .resolution(current: "2560×1440 · 1x · 60Hz", target: "2560×1440 · HiDPI · 75Hz"),
            .color(current: "8-bit YCbCr 4:4:4 Limited", target: "8-bit RGB Full"),
        ]))
        XCTAssertEqual(card.modeTitle, "2560×1440 · HiDPI · 75Hz", "menus show the target")

        let colorOnly = DisplayCardState.make(snapshot(color: Fixture.ycbcr75), showAllModes: false)
        XCTAssertEqual(colorOnly.health, .mismatch([.color(current: "8-bit YCbCr 4:4:4 Limited", target: "8-bit RGB Full")]))

        let unreadable = DisplayCardState.make(snapshot(mode: nil, color: nil), showAllModes: false)
        XCTAssertEqual(unreadable.health, .mismatch([.resolutionUnreadable, .colorUnreadable]))
    }

    func testCardStateUnconfiguredAndAsleep() {
        let unconfigured = DisplayCardState.make(snapshot(target: nil), showAllModes: false)
        XCTAssertEqual(unconfigured.health, .unconfigured)
        XCTAssertEqual(unconfigured.name, "DELL S2721DS")
        XCTAssertEqual(unconfigured.modeTitle, "2560×1440 · HiDPI · 75Hz")
        XCTAssertFalse(unconfigured.isConfigured)

        let asleep = DisplayCardState.make(snapshot(mode: Fixture.native60, color: Fixture.ycbcr60, active: false), showAllModes: false)
        XCTAssertEqual(asleep.health, .asleep, "sleeping displays are not reported as broken")

        var nameless = snapshot(target: nil)
        nameless.display.name = nil
        XCTAssertNil(DisplayCardState.make(nameless, showAllModes: false).name, "the app supplies a localized fallback")
    }

    func testPanelStatus() {
        let ok = DisplayCardState.make(snapshot(), showAllModes: false)
        let bad = DisplayCardState.make(snapshot(color: Fixture.ycbcr75), showAllModes: false)
        let asleep = DisplayCardState.make(snapshot(active: false), showAllModes: false)
        let free = DisplayCardState.make(snapshot(target: nil), showAllModes: false)

        XCTAssertEqual(PanelStatus.make(cards: [ok, bad], guardEnabled: true), .issues(1))
        XCTAssertEqual(PanelStatus.make(cards: [ok, bad], guardEnabled: false), .paused)
        XCTAssertEqual(PanelStatus.make(cards: [ok, asleep], guardEnabled: true), .allCompliant)
        XCTAssertEqual(PanelStatus.make(cards: [asleep], guardEnabled: true), .asleep)
        XCTAssertEqual(PanelStatus.make(cards: [free], guardEnabled: true), .unconfigured)
        XCTAssertEqual(PanelStatus.make(cards: [], guardEnabled: true), .noDisplays)

        XCTAssertEqual(PanelStatus.allCompliant.symbol, "display.2")
        XCTAssertEqual(PanelStatus.issues(1).symbol, "display.trianglebadge.exclamationmark")
        XCTAssertEqual(PanelStatus.paused.symbol, "pause.rectangle")
    }

    func testConfiguredDisplayRowsShowPresence() {
        var offline = Fixture.target(Fixture.adapterUUID, retrain: true)
        offline.name = nil
        let third = DisplayTarget(uuid: "11111111-2222-3333-4444-555555555555", width: 1920, height: 1080, hidpi: false, refreshRate: 60)
        let config = Fixture.config([Fixture.target(), offline, third])
        let online = [
            ExternalDisplay(displayID: 1, uuid: Fixture.directUUID, name: "Dell", isActive: true),
            ExternalDisplay(displayID: 2, uuid: Fixture.adapterUUID.lowercased(), name: "Dell adapter", isActive: false),
        ]
        let rows = ConfiguredDisplayRow.rows(config: config, online: online)
        XCTAssertEqual(rows.map(\.presence), [.online, .asleep, .offline])
        XCTAssertEqual(rows[0].name, "direct")
        XCTAssertEqual(rows[1].name, "Dell adapter", "falls back to the system name")
        XCTAssertTrue(rows[1].retrainOnConnect)
        XCTAssertEqual(rows[2].targetSummary, "1920×1080 1x · 60Hz · 8-bit RGB Full")
    }
}
