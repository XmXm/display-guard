@testable import DisplayGuardCore
import XCTest

final class ConfigTests: XCTestCase {
    func testDecodeAppliesDefaults() throws {
        let json = """
        {"displays":[{"uuid":"\(Fixture.directUUID)","width":2560,"height":1440,"hidpi":true,"refreshRate":75}]}
        """
        let config = try DisplayGuardConfig.decode(Data(json.utf8))
        XCTAssertEqual(config.retryDelaysSeconds, [1.5, 4.0, 8.0])
        let t = try XCTUnwrap(config.displays.first)
        XCTAssertNil(t.name)
        XCTAssertEqual(t.colorMode, "RGBFullRange")
        XCTAssertEqual(t.bitDepth, 8)
        XCTAssertEqual(t.hdrMode, "SDR")
        XCTAssertTrue(t.restoreGamma)
        XCTAssertFalse(t.retrainOnConnect)
    }

    func testRoundTripPreservesEveryField() throws {
        let config = DisplayGuardConfig(retryDelaysSeconds: [2, 5], displays: [
            Fixture.target(Fixture.directUUID),
            DisplayTarget(uuid: Fixture.adapterUUID, name: "adapter", width: 1920, height: 1080, hidpi: false, refreshRate: 74.97,
                          colorMode: "RGBLimitedRange", bitDepth: 10, hdrMode: "HDR10", restoreGamma: false, retrainOnConnect: true),
        ])
        let decoded = try DisplayGuardConfig.decode(try config.encoded())
        XCTAssertEqual(decoded, config)
        let text = String(decoding: try config.encoded(), as: UTF8.self)
        XCTAssertTrue(text.contains("\"retrainOnConnect\" : true"))
    }

    func testWriteAndLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("display-guard-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nested/config.json")
        let config = Fixture.config([Fixture.target()])
        try config.write(to: url)
        XCTAssertEqual(try DisplayGuardConfig.load(from: url), config)
    }

    func testValidationRejectsBadConfigs() {
        let dup = Fixture.config([Fixture.target(), Fixture.target(Fixture.directUUID.lowercased())])
        XCTAssertThrowsError(try dup.validate())
        XCTAssertThrowsError(try DisplayGuardConfig(retryDelaysSeconds: [], displays: []).validate())
        var bad = Fixture.target()
        bad.uuid = "not-a-uuid"
        XCTAssertThrowsError(try Fixture.config([bad]).validate())
        XCTAssertThrowsError(try DisplayGuardConfig.decode(Data(#"{"displays":[{"uuid":"\#(Fixture.directUUID)"}]}"#.utf8))) { error in
            XCTAssertTrue("\(error)".contains("missing key 'width'"), "\(error)")
        }
    }

    func testTargetLookupIsCaseInsensitive() {
        let config = Fixture.config([Fixture.target()])
        XCTAssertNotNil(config.target(forUUID: Fixture.directUUID.lowercased()))
        XCTAssertNil(config.target(forUUID: Fixture.adapterUUID))
    }
}

final class ModeMatcherTests: XCTestCase {
    func testHiDPITargetPicksBackingScaleMode() {
        let best = ModeMatcher.bestMode(for: Fixture.target(), in: Fixture.modes)
        XCTAssertEqual(best, Fixture.hidpi75)
    }

    func testOneXTargetPicksNativeMode() {
        var target = Fixture.target()
        target.hidpi = false
        XCTAssertEqual(ModeMatcher.bestMode(for: target, in: Fixture.modes), Fixture.native75)
        XCTAssertFalse(ModeMatcher.matches(Fixture.native75, Fixture.target()))
        XCTAssertFalse(ModeMatcher.matches(Fixture.hidpi75, target))
    }

    func testFractionalRefreshMatches() {
        var fractional = Fixture.hidpi75
        fractional.refreshRate = 74.97
        XCTAssertTrue(ModeMatcher.matches(fractional, Fixture.target()))
        var target = Fixture.target()
        target.refreshRate = 74.97
        XCTAssertTrue(ModeMatcher.matches(Fixture.hidpi75, target))
        XCTAssertFalse(ModeMatcher.matches(Fixture.native60, target))
    }

    func testMissingModeReturnsNil() {
        var target = Fixture.target()
        target.refreshRate = 144
        XCTAssertNil(ModeMatcher.bestMode(for: target, in: Fixture.modes))
    }

    func testRetrainColorModeKeepsTimingAndAvoidsHDR() {
        XCTAssertEqual(ModeMatcher.retrainColorMode(for: Fixture.target(), current: Fixture.rgb75, in: Fixture.colorModes), Fixture.ycbcr75)
        XCTAssertEqual(ModeMatcher.retrainColorMode(for: Fixture.target(), current: Fixture.rgb60, in: Fixture.colorModes), Fixture.ycbcr60)
        let limited10 = ColorMode(id: 6, width: 2560, height: 1440, refreshRate: 74.97, bitDepth: 10, colorMode: "RGBLimitedRange", hdrMode: "SDR")
        XCTAssertEqual(ModeMatcher.retrainColorMode(for: Fixture.target(), current: Fixture.rgb75, in: [limited10, Fixture.ycbcr75, Fixture.rgb75]), Fixture.ycbcr75)
        XCTAssertNil(ModeMatcher.retrainColorMode(for: Fixture.target(), current: Fixture.rgb75, in: [Fixture.rgb75, Fixture.hdr75, Fixture.ycbcr60]))
    }

    func testColorMatchingIsCaseInsensitiveAndChecksDepthAndHDR() {
        var target = Fixture.target()
        target.colorMode = "rgbfullrange"
        XCTAssertTrue(ModeMatcher.colorMatches(Fixture.rgb75, target))
        XCTAssertFalse(ModeMatcher.colorMatches(Fixture.ycbcr75, target))
        var deep = Fixture.rgb75
        deep.bitDepth = 10
        XCTAssertFalse(ModeMatcher.colorMatches(deep, target))
        var hdr = Fixture.rgb75
        hdr.hdrMode = "HDR10"
        XCTAssertFalse(ModeMatcher.colorMatches(hdr, target))
    }

    func testBestColorModeKeepsCurrentTiming() {
        XCTAssertEqual(ModeMatcher.bestColorMode(for: Fixture.target(), current: Fixture.ycbcr75, in: Fixture.colorModes), Fixture.rgb75)
        XCTAssertEqual(ModeMatcher.bestColorMode(for: Fixture.target(), current: Fixture.ycbcr60, in: Fixture.colorModes), Fixture.rgb60)
        var vrr = Fixture.ycbcr75
        vrr.isVRR = true
        XCTAssertNil(ModeMatcher.bestColorMode(for: Fixture.target(), current: vrr, in: Fixture.colorModes))
    }
}
