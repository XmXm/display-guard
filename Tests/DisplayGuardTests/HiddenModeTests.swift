@testable import DisplayGuardCore
import XCTest

final class HiddenModeTests: XCTestCase {
    private func descriptionBytes(id: UInt32, flags: UInt32 = 0, width: UInt32, height: UInt32, freq: UInt16, density: Float) -> [UInt8] {
        var bytes = [UInt8](repeating: 0xAB, count: CGSModeRecord.byteCount)
        bytes.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: id, toByteOffset: 0, as: UInt32.self)
            raw.storeBytes(of: flags, toByteOffset: 4, as: UInt32.self)
            raw.storeBytes(of: width, toByteOffset: 8, as: UInt32.self)
            raw.storeBytes(of: height, toByteOffset: 12, as: UInt32.self)
            raw.storeBytes(of: freq, toByteOffset: 190, as: UInt16.self)
            raw.storeBytes(of: density, toByteOffset: 208, as: Float.self)
        }
        return bytes
    }

    func testDecodesCGSDescriptionLayout() throws {
        let bytes = descriptionBytes(id: 212, width: 2560, height: 1440, freq: 75, density: 2)
        let record = try XCTUnwrap(bytes.withUnsafeBytes { CGSModeRecord(bytes: $0) })
        XCTAssertEqual(record, CGSModeRecord(modeID: 212, width: 2560, height: 1440, refreshRate: 75, density: 2))
        XCTAssertTrue(record.isUsable)

        let unusable = descriptionBytes(id: 252, flags: 0x4000_0000, width: 1280, height: 720, freq: 60, density: 1)
        XCTAssertEqual(unusable.withUnsafeBytes { CGSModeRecord(bytes: $0) }?.isUsable, false)
        XCTAssertNil(Array(bytes.prefix(100)).withUnsafeBytes { CGSModeRecord(bytes: $0) })
    }

    func testHiddenModesAreUsableHiDPIOnlyAndNotAlreadyListed() {
        let records = [
            CGSModeRecord(modeID: 200, width: 2544, height: 1431, refreshRate: 75, density: 2), // CG lists it
            CGSModeRecord(modeID: 202, width: 2560, height: 1440, refreshRate: 75, density: 1), // 1x
            CGSModeRecord(modeID: 212, width: 2560, height: 1440, refreshRate: 75, density: 2), // hidden HiDPI
            CGSModeRecord(modeID: 213, width: 2560, height: 1440, refreshRate: 60, density: 2), // hidden HiDPI
            CGSModeRecord(modeID: 299, flags: CGSModeRecord.unusableFlag, width: 1920, height: 1080, refreshRate: 60, density: 2),
            CGSModeRecord(modeID: 300, width: 0, height: 0, refreshRate: 0, density: 2),
        ]
        let hidden = HiddenModes.hiddenHiDPIModes(records: records, knownIDs: [200, 202])
        XCTAssertEqual(hidden.map(\.ioModeID), [212, 213])
        XCTAssertEqual(hidden.first, Fixture.hiddenHidpi75)
        XCTAssertTrue(hidden.allSatisfy { $0.isHidden && $0.isHiDPI })
    }

    func testBestModePrefersPublicOverHidden() {
        XCTAssertEqual(ModeMatcher.bestMode(for: Fixture.target(), in: [Fixture.hiddenHidpi75, Fixture.hidpi75]), Fixture.hidpi75)
        XCTAssertEqual(ModeMatcher.bestMode(for: Fixture.target(), in: [Fixture.native75, Fixture.scaled2544, Fixture.hiddenHidpi75]), Fixture.hiddenHidpi75)
    }

    func testReconcilerRecoversHiDPIThroughHiddenMode() {
        // #11: stuck at 2544x1431 HiDPI, CG no longer lists 2560x1440 HiDPI.
        let backend = FakeBackend()
        backend.add(2, uuid: Fixture.adapterUUID, mode: Fixture.scaled2544)
        backend.states[2]?.modes = [Fixture.native75, Fixture.native60, Fixture.scaled2544, Fixture.hiddenHidpi75]
        let report = Reconciler(backend: backend, logger: NullLogger())
            .run(config: Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)]))
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(backend.calls, ["setMode 2 5120x2880@75 hidden", "restoreGamma"])
        XCTAssertEqual(backend.states[2]?.mode, Fixture.hiddenHidpi75)
    }

    func testHiddenOnlyModeIsUsedAfterHotplugRetrain() {
        let backend = FakeBackend()
        backend.add(2, uuid: Fixture.adapterUUID, mode: Fixture.native75)
        backend.states[2]?.modes = [Fixture.native75, Fixture.native60, Fixture.hiddenHidpi75]
        Reconciler(backend: backend, logger: NullLogger()).run(
            config: Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)]),
            request: ReconcileRequest(retrainUUIDs: [Fixture.adapterUUID])
        )
        XCTAssertEqual(backend.calls, [
            "setMode 2 5120x2880@75 hidden",
            "setColor 2 YCbCr444LimitedRange@75",
            "setColor 2 RGBFullRange@75",
            "restoreGamma",
        ])
    }
}
