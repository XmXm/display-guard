@testable import DisplayGuardCore
import XCTest

final class ReconcilerTests: XCTestCase {
    private var backend: FakeBackend!
    private var reconciler: Reconciler!

    override func setUp() {
        backend = FakeBackend()
        reconciler = Reconciler(backend: backend, logger: NullLogger())
    }

    func testCompliantDisplayIsNoOp() {
        backend.add(1, uuid: Fixture.directUUID)
        let report = reconciler.run(config: Fixture.config([Fixture.target()]))
        XCTAssertEqual(backend.calls, [])
        XCTAssertTrue(report.succeeded)
        XCTAssertFalse(report.changed)
        XCTAssertEqual(report.outcomes.count, 1)
    }

    func testRepeatedRunsStayNoOpAfterFix() {
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native60, color: Fixture.ycbcr60)
        let config = Fixture.config([Fixture.target()])
        XCTAssertTrue(reconciler.run(config: config).changed)
        let before = backend.calls.count
        let second = reconciler.run(config: config)
        XCTAssertFalse(second.changed)
        XCTAssertEqual(backend.calls.count, before)
    }

    func testResolutionFirstThenColorThenGammaOnce() {
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native60, color: Fixture.ycbcr60)
        let report = reconciler.run(config: Fixture.config([Fixture.target()]))
        XCTAssertEqual(backend.calls, ["setMode 1 5120x2880@75", "setColor 1 RGBFullRange@75", "restoreGamma"])
        XCTAssertTrue(report.succeeded)
        XCTAssertTrue(report.gammaRestored)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.hidpi75)
        XCTAssertEqual(backend.states[1]?.color, Fixture.rgb75)
    }

    func testColorStillFixedWhenModeSwitchResetsEncoding() {
        // Crisp bug: after a pixel-size change it skipped the color fix.
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native75, color: Fixture.rgb75)
        backend.colorAfterModeChange = "YCbCr444LimitedRange"
        let report = reconciler.run(config: Fixture.config([Fixture.target()]))
        XCTAssertEqual(backend.setCalls, ["setMode 1 5120x2880@75", "setColor 1 RGBFullRange@75"])
        XCTAssertEqual(backend.states[1]?.color, Fixture.rgb75)
        XCTAssertTrue(report.outcomes[0].modeChanged)
        XCTAssertTrue(report.outcomes[0].colorChanged)
    }

    func testColorOnlyMismatchDoesNotTouchResolution() {
        backend.add(1, uuid: Fixture.directUUID, color: Fixture.ycbcr75)
        reconciler.run(config: Fixture.config([Fixture.target()]))
        XCTAssertEqual(backend.calls, ["setColor 1 RGBFullRange@75", "restoreGamma"])
    }

    func testRetrainOnlyWhenAllowedAndConfigured() {
        backend.add(2, uuid: Fixture.adapterUUID)
        let config = Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)])

        reconciler.run(config: config)
        XCTAssertEqual(backend.calls, [], "steady state must not retrain")

        let report = reconciler.run(config: config, request: ReconcileRequest(retrainUUIDs: [Fixture.adapterUUID]))
        XCTAssertEqual(backend.calls, ["setColor 2 YCbCr444LimitedRange@75", "setColor 2 RGBFullRange@75", "restoreGamma"])
        XCTAssertTrue(report.outcomes[0].retrained)
        XCTAssertEqual(backend.states[2]?.color, Fixture.rgb75)
    }

    func testExplicitRetrainRequestIgnoresConnectFlag() {
        // Callers decide (UI button / hotplug filter); the reconciler just does it.
        backend.add(1, uuid: Fixture.directUUID)
        reconciler.run(config: Fixture.config([Fixture.target(retrain: false)]),
                       request: ReconcileRequest(retrainUUIDs: [Fixture.directUUID]))
        XCTAssertEqual(backend.setCalls, ["setColor 1 YCbCr444LimitedRange@75", "setColor 1 RGBFullRange@75"])
    }

    func testOffTargetEncodingFixIsTheRetrain() {
        backend.add(2, uuid: Fixture.adapterUUID, color: Fixture.ycbcr75)
        let report = reconciler.run(config: Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)]),
                                    request: ReconcileRequest(retrainUUIDs: [Fixture.adapterUUID]))
        XCTAssertEqual(backend.calls, ["setColor 2 RGBFullRange@75", "restoreGamma"])
        XCTAssertFalse(report.outcomes[0].retrained)
    }

    func testRetrainNeverLeavesTargetCGMode() {
        // Regression (#11): a 1x@60 detour made macOS drop the 5120x2880 backing mode.
        backend.add(2, uuid: Fixture.adapterUUID, mode: Fixture.native60, color: Fixture.rgb60)
        reconciler.run(config: Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)]),
                       request: ReconcileRequest(retrainUUIDs: [Fixture.adapterUUID]))
        XCTAssertEqual(backend.calls, ["setMode 2 5120x2880@75", "setColor 2 YCbCr444LimitedRange@75", "setColor 2 RGBFullRange@75", "restoreGamma"])
        XCTAssertEqual(backend.calls.filter { $0.hasPrefix("setMode") }, ["setMode 2 5120x2880@75"])
    }

    func testRetrainSkippedWithoutAlternateEncoding() {
        backend.add(2, uuid: Fixture.adapterUUID)
        backend.states[2]?.colorModes = [Fixture.rgb75, Fixture.hdr75]
        let report = reconciler.run(config: Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)]),
                                    request: ReconcileRequest(retrainUUIDs: [Fixture.adapterUUID]))
        XCTAssertEqual(backend.calls, [])
        XCTAssertTrue(report.succeeded)
        XCTAssertFalse(report.outcomes[0].retrained)
    }

    func testGammaRestoredOnceForSeveralChangedDisplays() {
        backend.add(1, uuid: Fixture.directUUID, color: Fixture.ycbcr75)
        backend.add(2, uuid: Fixture.adapterUUID, color: Fixture.ycbcr75)
        reconciler.run(config: Fixture.config([Fixture.target(), Fixture.target(Fixture.adapterUUID)]))
        XCTAssertEqual(backend.gammaRestores, 1)
        XCTAssertEqual(backend.calls.last, "restoreGamma")
    }

    func testForcedGammaRestoreRespectsTargetFlag() {
        backend.add(1, uuid: Fixture.directUUID)
        reconciler.run(config: Fixture.config([Fixture.target(restoreGamma: false)]), request: ReconcileRequest(forceGammaRestore: true))
        XCTAssertEqual(backend.gammaRestores, 0)
        reconciler.run(config: Fixture.config([Fixture.target()]), request: ReconcileRequest(forceGammaRestore: true))
        XCTAssertEqual(backend.calls, ["restoreGamma"])
    }

    func testDryRunTouchesNothing() {
        backend.add(2, uuid: Fixture.adapterUUID, mode: Fixture.native60, color: Fixture.rgb60)
        let report = reconciler.run(config: Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)]),
                                    request: ReconcileRequest(retrainUUIDs: [Fixture.adapterUUID], forceGammaRestore: true, dryRun: true))
        XCTAssertEqual(backend.calls, [])
        XCTAssertTrue(report.outcomes[0].retrained)
        XCTAssertTrue(report.outcomes[0].modeChanged)
        XCTAssertFalse(report.gammaRestored)
    }

    func testFilterAndOfflineReporting() {
        backend.add(1, uuid: Fixture.directUUID, color: Fixture.ycbcr75)
        let config = Fixture.config([Fixture.target(), Fixture.target(Fixture.adapterUUID)])
        let filtered = reconciler.run(config: config, request: ReconcileRequest(uuidFilter: [Fixture.adapterUUID]))
        XCTAssertEqual(filtered.outcomes, [])
        XCTAssertEqual(filtered.offline, [Fixture.adapterUUID])
        XCTAssertEqual(backend.calls, [])
    }

    func testUnverifiedColorIsReportedAsFailure() {
        backend.add(1, uuid: Fixture.directUUID, color: Fixture.ycbcr75)
        backend.ignoreColorSets = true
        let report = reconciler.run(config: Fixture.config([Fixture.target()]))
        XCTAssertFalse(report.succeeded)
        XCTAssertTrue(report.outcomes[0].errors.joined().contains("not verified"))
    }

    func testMissingTargetModeStillFixesColor() {
        backend.add(1, uuid: Fixture.directUUID, color: Fixture.ycbcr75)
        var target = Fixture.target()
        target.refreshRate = 144
        let report = reconciler.run(config: Fixture.config([target]))
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(backend.setCalls, ["setColor 1 RGBFullRange@75"])
    }

    func testNotReadyTimingIsTransientNotAnErrorLog() {
        final class Capture: Logger {
            var levels: [LogLevel] = []
            func log(_ level: LogLevel, _ message: String) { levels.append(level) }
        }
        let capture = Capture()
        backend.add(2, uuid: Fixture.adapterUUID, color: Fixture.notReady)
        let report = Reconciler(backend: backend, logger: capture).run(
            config: Fixture.config([Fixture.target(Fixture.adapterUUID, retrain: true)]),
            request: ReconcileRequest(retrainUUIDs: [Fixture.adapterUUID])
        )
        XCTAssertEqual(backend.calls, [])
        XCTAssertFalse(report.succeeded, "not compliant yet")
        XCTAssertTrue(report.outcomes[0].retrainDeferred)
        XCTAssertFalse(capture.levels.contains(.error))
    }

    func testInactiveDisplayIsSkipped() {
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native60, active: false)
        let report = reconciler.run(config: Fixture.config([Fixture.target()]))
        XCTAssertEqual(backend.calls, [])
        XCTAssertEqual(report.inactive, [Fixture.directUUID])
        XCTAssertEqual(report.outcomes, [])
        XCTAssertTrue(report.succeeded)
    }
}
