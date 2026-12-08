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

    func testResolutionsAreDedupedAcrossRefreshRates() {
        let modes = Fixture.modes + [odd, low, hiddenDuplicate, hidden60, unusable]
        let groups = ModeGrouping.groups(modes: modes, current: Fixture.hidpi75, target: Fixture.target(), showAll: false)
        XCTAssertEqual(groups.map(\.kind), [.hidpi, .standard])
        XCTAssertEqual(groups[0].options.map(\.label), ["2560×1440", "1280×720"])
        XCTAssertEqual(groups[1].options.map(\.label), ["2560×1440"], "75, 60 and 30 Hz collapse into one entry")

        let top = groups[0].options[0]
        XCTAssertTrue(top.isCurrent)
        XCTAssertTrue(top.isTarget)
        XCTAssertFalse(top.isHidden)
        XCTAssertEqual(top.modes.map(\.refreshRate), [75, 60], "one mode per rate, highest first")
        XCTAssertFalse(top.modes[0].isHidden, "public mode wins over a hidden duplicate")
        XCTAssertTrue(top.modes[1].isHidden, "hidden-only rates are offered")
    }

    func testShowAllListsEverySizeOnce() {
        let all = ModeGrouping.groups(modes: Fixture.modes + [odd, low, unusable], current: Fixture.hidpi75, target: nil, showAll: true)
        let labels = all.flatMap { $0.options.map(\.label) }
        XCTAssertEqual(labels, ["2560×1440", "1280×720", "2560×1440", "1280×1024"])
        XCTAssertFalse(all[1].options.contains { $0.width == 1280 && $0.height == 720 }, "unusable modes never listed")
    }

    /// A 2560×1440 panel whose override offers a HiDPI size every 16 pt (81 sizes).
    private var dense: [DisplayMode] {
        let hidpi: [DisplayMode] = (0...80).map { (step: Int) -> DisplayMode in
            let width: Int = 2560 - 16 * step
            let height: Int = 1440 - 9 * step
            let id: Int32 = Int32(1000 + step)
            return DisplayMode(width: width, height: height, pixelWidth: 2 * width, pixelHeight: 2 * height, refreshRate: 75, ioModeID: id)
        }
        return hidpi + [Fixture.native75, Fixture.native60]
    }

    func testDefaultListIsCuratedFromDenseOverride() {
        let groups = ModeGrouping.groups(modes: dense, current: dense[0], target: Fixture.target(), showAll: false)
        XCTAssertEqual(groups[0].options.map(\.label),
                       ["2560×1440", "2304×1296", "2048×1152", "1920×1080", "1680×945", "1600×900", "1440×810", "1280×720"])
        let widths = groups[0].options.map(\.width)
        XCTAssertTrue(zip(widths, widths.dropFirst()).allSatisfy { $0 - $1 >= 64 }, "no near-duplicate neighbours")

        let all = ModeGrouping.groups(modes: dense, current: dense[0], target: nil, showAll: true)
        XCTAssertEqual(all[0].options.count, 81)
    }

    func testCuratedListKeepsCurrentAndTarget() {
        let current = dense[1] // 2544×1431, an uncommon size
        var target = Fixture.target()
        target.width = 2224
        target.height = 1251
        let labels = ModeGrouping.groups(modes: dense, current: current, target: target, showAll: false)[0].options.map(\.label)
        XCTAssertTrue(labels.contains("2544×1431"))
        XCTAssertTrue(labels.contains("2224×1251"))
        XCTAssertEqual(labels.count, 10)
    }

    func testResolutionOptionPicksRefreshRate() throws {
        let option = try XCTUnwrap(ModeGrouping.groups(modes: Fixture.modes + [hidden60], current: nil, target: nil, showAll: true)[0].options.first)
        XCTAssertEqual(option.mode(preferring: 60), hidden60, "keeps the requested rate when offered")
        XCTAssertEqual(option.mode(preferring: 59.94), hidden60, "fractional rates match")
        XCTAssertEqual(option.mode(preferring: 144), Fixture.hidpi75, "otherwise the highest rate")
        XCTAssertEqual(option.mode(preferring: nil), Fixture.hidpi75)
    }

    func testRefreshRateOptions() throws {
        let groups = ModeGrouping.groups(modes: Fixture.modes, current: Fixture.native60, target: Fixture.target(), showAll: true)
        let native = try XCTUnwrap(groups[1].options.first)
        let rates = RefreshRateOptions.options(for: native, current: Fixture.native60, target: nil)
        XCTAssertEqual(rates.map(\.label), ["75 Hz", "60 Hz"])
        XCTAssertEqual(rates.map(\.isCurrent), [false, true])
        XCTAssertEqual(rates[0].mode, Fixture.native75)
        XCTAssertEqual(RefreshRateOptions.options(for: nil, current: nil, target: nil), [])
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
        XCTAssertEqual(card.modeTitle, "2560×1440 · HiDPI")
        XCTAssertEqual(card.refreshTitle, "75Hz")
        XCTAssertEqual(card.colorTitle, "8-bit RGB Full")
        XCTAssertEqual(card.refreshOptions.map(\.label), ["75 Hz"], "rates of the target resolution")
        XCTAssertTrue(card.refreshOptions[0].isTarget)
        XCTAssertTrue(card.isConfigured)
    }

    func testCardStateReportsStructuredDeviations() {
        let card = DisplayCardState.make(snapshot(mode: Fixture.native60, color: Fixture.ycbcr60), showAllModes: false)
        XCTAssertEqual(card.health, .mismatch([
            .resolution(current: "2560×1440 · 1x · 60Hz", target: "2560×1440 · HiDPI · 75Hz"),
            .color(current: "8-bit YCbCr 4:4:4 Limited", target: "8-bit RGB Full"),
        ]))
        XCTAssertEqual(card.modeTitle, "2560×1440 · HiDPI", "menus show the target")

        let colorOnly = DisplayCardState.make(snapshot(color: Fixture.ycbcr75), showAllModes: false)
        XCTAssertEqual(colorOnly.health, .mismatch([.color(current: "8-bit YCbCr 4:4:4 Limited", target: "8-bit RGB Full")]))

        let unreadable = DisplayCardState.make(snapshot(mode: nil, color: nil), showAllModes: false)
        XCTAssertEqual(unreadable.health, .mismatch([.resolutionUnreadable, .colorUnreadable]))
    }

    func testCardStateUnconfiguredAndAsleep() {
        let unconfigured = DisplayCardState.make(snapshot(target: nil), showAllModes: false)
        XCTAssertEqual(unconfigured.health, .unconfigured)
        XCTAssertEqual(unconfigured.name, "DELL S2721DS")
        XCTAssertEqual(unconfigured.modeTitle, "2560×1440 · HiDPI")
        XCTAssertEqual(unconfigured.refreshTitle, "75Hz")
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

    func testSettingsRowsListConfiguredThenUnguardedDisplays() {
        var offline = Fixture.target(Fixture.adapterUUID, retrain: true)
        offline.name = nil
        let third = DisplayTarget(uuid: "11111111-2222-3333-4444-555555555555", width: 1920, height: 1080, hidpi: false, refreshRate: 60)
        let config = Fixture.config([Fixture.target(), offline, third])
        let online = [
            ExternalDisplay(displayID: 1, uuid: Fixture.directUUID, name: "Dell", isActive: true),
            ExternalDisplay(displayID: 2, uuid: Fixture.adapterUUID.lowercased(), name: "Dell adapter", isActive: false),
            ExternalDisplay(displayID: 7, uuid: "22222222-3333-4444-5555-666666666666", name: "Spare", isActive: true),
        ]
        let rows = SettingsDisplayRow.rows(config: config, online: online)
        XCTAssertEqual(rows.map(\.presence), [.online, .asleep, .offline, .online])
        XCTAssertEqual(rows.map(\.isConfigured), [true, true, true, false])
        XCTAssertEqual(rows.map(\.displayID), [1, 2, nil, 7])
        XCTAssertNil(rows[3].targetSummary)
        XCTAssertEqual(rows[3].name, "Spare")
        XCTAssertEqual(rows[0].name, "direct")
        XCTAssertEqual(rows[1].name, "Dell adapter", "falls back to the system name")
        XCTAssertTrue(rows[1].retrainOnConnect)
        XCTAssertEqual(rows[2].targetSummary, "1920×1080 1x · 60Hz · 8-bit RGB Full")
    }
}
