import CoreGraphics
@testable import DisplayGuardCore
import XCTest

final class DaemonCoordinatorTests: XCTestCase {
    private var backend: FakeBackend!
    private var scheduler: FakeScheduler!
    private var coordinator: DaemonCoordinator!

    private func makeCoordinator(_ targets: [DisplayTarget]) {
        backend = backend ?? FakeBackend()
        scheduler = FakeScheduler()
        coordinator = DaemonCoordinator(
            config: Fixture.config(targets),
            reconciler: Reconciler(backend: backend, logger: NullLogger()),
            scheduler: scheduler,
            logger: NullLogger()
        )
    }

    /// Delivers the `.setModeFlag` echoes our own changes produce, 100ms later.
    private func deliverEchoes() {
        let ids = backend.emittedEvents
        backend.emittedEvents.removeAll()
        for id in ids {
            coordinator.handleReconfiguration(displayID: id, flags: [.setModeFlag])
        }
    }

    private var retrainCount: Int { backend.calls.filter { $0.hasPrefix("setColor") && $0.contains("YCbCr") }.count }

    override func setUp() {
        backend = FakeBackend()
    }

    func testStartupRunsOnePlainPass() {
        backend.add(2, uuid: Fixture.adapterUUID, color: Fixture.ycbcr75)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.start()
        scheduler.advance(to: 0.9)
        XCTAssertEqual(coordinator.history.count, 0)
        scheduler.advance(to: 1.0)
        XCTAssertEqual(coordinator.history.count, 1)
        XCTAssertEqual(backend.calls, ["setColor 2 RGBFullRange@75", "restoreGamma"], "startup never retrains")
        XCTAssertEqual(scheduler.pendingTimes, [])
    }

    func testHotplugRetrainsOnceAndRetriesAreNoOps() {
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])

        coordinator.handleReconfiguration(displayID: 2, flags: [.beginConfigurationFlag])
        XCTAssertEqual(scheduler.pendingTimes, [])

        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag, .enabledFlag])
        XCTAssertEqual(scheduler.pendingTimes, [1.5, 4.0, 8.0])

        scheduler.advance(to: 1.5)
        XCTAssertEqual(backend.calls, ["setColor 2 YCbCr444LimitedRange@75", "setColor 2 RGBFullRange@75", "restoreGamma"])

        let afterFirst = backend.calls.count
        scheduler.advance(to: 20)
        XCTAssertEqual(coordinator.history.count, 3)
        XCTAssertEqual(backend.calls.count, afterFirst, "steady-state retries must not touch the display")
        XCTAssertFalse(coordinator.history[1].changed)
        XCTAssertFalse(coordinator.history[2].changed)
    }

    func testRetrainHappensOnlyForTheConnectedDisplay() {
        backend.add(1, uuid: Fixture.directUUID)
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.directUUID, retrain: true), Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 1, flags: [.addFlag])
        scheduler.advance(to: 20)
        XCTAssertEqual(backend.setCalls, ["setColor 1 YCbCr444LimitedRange@75", "setColor 1 RGBFullRange@75"])
    }

    func testRetryAfterFailedFirstPassDoesNotRetrainAgain() {
        // Target CG mode missing (#11 state): every pass fails, but only pass 1 retrains.
        backend.add(2, uuid: Fixture.adapterUUID, mode: Fixture.native75)
        backend.states[2]?.modes = [Fixture.native75, Fixture.native60]
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 20)
        XCTAssertEqual(retrainCount, 1)
        XCTAssertEqual(coordinator.history.count, 3)
        XCTAssertTrue(coordinator.history.allSatisfy { !$0.succeeded })
        XCTAssertFalse(backend.calls.contains { $0.hasPrefix("setMode") })
    }

    func testNotReadyFirstPassKeepsPendingRetrain() {
        backend.add(2, uuid: Fixture.adapterUUID, color: Fixture.notReady)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 1.5)
        XCTAssertEqual(retrainCount, 0)
        backend.states[2]?.color = Fixture.rgb75 // link came up
        scheduler.advance(to: 20)
        XCTAssertEqual(retrainCount, 1)
        XCTAssertEqual(backend.states[2]?.color, Fixture.rgb75)
    }

    func testInactiveFirstPassKeepsPendingRetrain() {
        backend.add(2, uuid: Fixture.adapterUUID, active: false)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 1.5)
        XCTAssertEqual(coordinator.history.last?.inactive, [Fixture.adapterUUID])
        XCTAssertEqual(retrainCount, 0)
        backend.states[2]?.display.isActive = true
        scheduler.advance(to: 20)
        XCTAssertEqual(retrainCount, 1)
    }

    func testHotplugBeforeDisplayIsOnlineKeepsRetrainForLaterPass() {
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        let saved = backend.states.removeValue(forKey: 2)
        scheduler.advance(to: 1.5)
        XCTAssertEqual(coordinator.history.last?.offline, [Fixture.adapterUUID])
        backend.states[2] = saved
        scheduler.advance(to: 20)
        XCTAssertEqual(retrainCount, 1)
    }

    func testDebouncedBurstKeepsPendingRetrain() {
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 0.5)
        coordinator.handleReconfiguration(displayID: 2, flags: [.setModeFlag]) // macOS picks a mode on connect
        XCTAssertEqual(scheduler.pendingTimes, [2.0, 4.5, 8.5])
        scheduler.advance(to: 1.5)
        XCTAssertEqual(backend.calls, [], "old burst was cancelled")
        scheduler.advance(to: 20, onTask: deliverEchoes)
        XCTAssertEqual(retrainCount, 1)
        XCTAssertEqual(coordinator.history.count, 3)
    }

    func testSelfChangeCooldownIgnoresOwnEcho() {
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native60)
        makeCoordinator([Fixture.target()])
        coordinator.handleWake("system wake")
        scheduler.advance(to: 1.5)
        XCTAssertTrue(coordinator.history[0].changed)

        coordinator.handleReconfiguration(displayID: 1, flags: [.setModeFlag])
        XCTAssertEqual(scheduler.pendingTimes, [4.0, 8.0], "echo within cooldown must not restart the burst")

        scheduler.advance(to: 4.1)
        coordinator.handleReconfiguration(displayID: 1, flags: [.setModeFlag])
        XCTAssertEqual(scheduler.pendingTimes, [5.6, 8.1, 12.1], "after cooldown an external change restarts the burst")
    }

    func testEchoLoopTerminates() {
        // Every change we make produces an echo event; the system must settle.
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native60, color: Fixture.ycbcr60)
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(), Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 120, onTask: deliverEchoes)
        XCTAssertEqual(scheduler.pendingTimes, [])
        XCTAssertEqual(backend.setCalls.count, 4) // 1: mode+color, 2: encoding toggle there and back
        XCTAssertEqual(retrainCount, 1)
        XCTAssertEqual(coordinator.history.count, 3)
    }

    func testExternalModeChangeIsReverted() {
        backend.add(1, uuid: Fixture.directUUID)
        makeCoordinator([Fixture.target()])
        backend.states[1]?.mode = Fixture.native75 // e.g. user or macOS changed it
        coordinator.handleReconfiguration(displayID: 1, flags: [.setModeFlag])
        scheduler.advance(to: 20)
        XCTAssertEqual(backend.calls, ["setMode 1 5120x2880@75", "restoreGamma"])
    }

    func testWakeRestoresGammaOnceWithoutRetrain() {
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleWake("system wake")
        coordinator.handleWake("screens wake")
        scheduler.advance(to: 20)
        XCTAssertEqual(backend.calls, ["restoreGamma"])
        XCTAssertEqual(coordinator.history.count, 3)
    }

    func testConnectRightAfterWakeDoesNotRetrain() {
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleWake("system wake")
        scheduler.advance(to: 1.0)
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 30)
        XCTAssertEqual(backend.calls, ["restoreGamma"])
    }

    func testWakeRightAfterConnectCancelsRetrain() {
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 0.5)
        coordinator.handleWake("screens wake")
        scheduler.advance(to: 30)
        XCTAssertEqual(backend.calls, ["restoreGamma"])
    }

    func testConnectLongAfterWakeRetrains() {
        backend.add(2, uuid: Fixture.adapterUUID)
        makeCoordinator([Fixture.target(Fixture.adapterUUID, retrain: true)])
        coordinator.handleWake("system wake")
        scheduler.advance(to: 30)
        coordinator.handleReconfiguration(displayID: 2, flags: [.addFlag])
        scheduler.advance(to: 60)
        XCTAssertEqual(retrainCount, 1)
    }

    func testHotplugWithoutRetrainFlagDoesNotRetrain() {
        backend.add(1, uuid: Fixture.directUUID)
        makeCoordinator([Fixture.target(retrain: false)])
        coordinator.handleReconfiguration(displayID: 1, flags: [.addFlag])
        scheduler.advance(to: 20)
        XCTAssertEqual(backend.calls, ["restoreGamma"])
    }

    func testEventsDuringOwnPassAreIgnored() {
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native60)
        scheduler = FakeScheduler()
        let executor = DeferredExecutor()
        coordinator = DaemonCoordinator(config: Fixture.config([Fixture.target()]), reconciler: Reconciler(backend: backend, logger: NullLogger()),
                                        scheduler: scheduler, executor: executor, logger: NullLogger())
        coordinator.handleWake("system wake")
        scheduler.advance(to: 1.5)
        XCTAssertTrue(coordinator.isBusy)
        coordinator.handleReconfiguration(displayID: 1, flags: [.setModeFlag]) // echo while the pass runs
        XCTAssertEqual(scheduler.pendingTimes, [4.0, 8.0])
        executor.runAll()
        XCTAssertFalse(coordinator.isBusy)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.hidpi75)
    }

    func testPausedGuardIgnoresEventsAndResumeReconciles() {
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native60)
        makeCoordinator([Fixture.target()])
        coordinator.handleWake("system wake")
        coordinator.setGuardEnabled(false)
        XCTAssertEqual(scheduler.pendingTimes, [], "pausing cancels pending passes")
        coordinator.handleReconfiguration(displayID: 1, flags: [.addFlag])
        coordinator.handleWake("screens wake")
        scheduler.advance(to: 30)
        XCTAssertEqual(backend.calls, [])

        coordinator.runManual(label: "manual", request: ReconcileRequest())
        XCTAssertEqual(backend.setCalls, ["setMode 1 5120x2880@75"], "manual passes run while paused")

        backend.states[1]?.mode = Fixture.native60
        coordinator.setGuardEnabled(true)
        scheduler.advance(to: 31)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.hidpi75)
    }

    func testEventsForUnconfiguredDisplaysAreIgnored() {
        backend.add(1, uuid: Fixture.directUUID)
        backend.add(7, uuid: "11111111-2222-3333-4444-555555555555")
        makeCoordinator([Fixture.target()])
        coordinator.handleReconfiguration(displayID: 7, flags: [.addFlag])
        coordinator.handleReconfiguration(displayID: 99, flags: [.setModeFlag])
        coordinator.handleReconfiguration(displayID: 1, flags: [.removeFlag])
        XCTAssertEqual(scheduler.pendingTimes, [])
    }
}
