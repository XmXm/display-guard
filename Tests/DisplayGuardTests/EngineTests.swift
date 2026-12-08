@testable import DisplayGuardApp
@testable import DisplayGuardCore
import XCTest

final class EngineTests: XCTestCase {
    private var dir: URL!
    private var url: URL!
    private var backend: FakeBackend!
    private var scheduler: FakeScheduler!
    private var events: FakeEventSource!
    private var engine: DisplayGuardEngine!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("display-guard-engine-\(UUID().uuidString)")
        url = dir.appendingPathComponent("config.json")
        backend = FakeBackend()
        scheduler = FakeScheduler()
        events = FakeEventSource()
    }

    override func tearDown() {
        engine?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeEngine(_ config: DisplayGuardConfig, executor: PassExecutor = InlineExecutor(), write: Bool = true, configError: String? = nil) throws {
        if write { try config.write(to: url) }
        engine = DisplayGuardEngine(
            config: config, configURL: url, backend: backend, logger: RingLogger(),
            scheduler: scheduler, executor: executor, eventSource: events,
            reconciler: Reconciler(backend: backend, logger: NullLogger()), configError: configError
        )
        engine.start(watchConfig: false)
    }

    private func onDisk() throws -> DisplayGuardConfig { try DisplayGuardConfig.load(from: url) }

    private var display1: ExternalDisplay { backend.externalDisplays().first { $0.displayID == 1 }! }

    func testUserModeSelectionIsSavedAppliedAndNotReverted() throws {
        backend.add(1, uuid: Fixture.directUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        scheduler.advance(to: 2) // startup pass: compliant

        try engine.selectMode(Fixture.native60, for: display1)

        let saved = try XCTUnwrap(try onDisk().target(forUUID: Fixture.directUUID))
        XCTAssertEqual([saved.width, saved.height], [2560, 1440])
        XCTAssertFalse(saved.hidpi)
        XCTAssertEqual(saved.refreshRate, 60)
        XCTAssertEqual(engine.config.target(forUUID: Fixture.directUUID), saved, "memory and disk agree")
        XCTAssertEqual(backend.states[1]?.mode, Fixture.native60)

        // The system echoes the change, later something else pokes the display: the guard keeps the user's choice.
        events.fire(1, [.setModeFlag])
        scheduler.advance(to: 10)
        events.fire(1, [.setModeFlag])
        events.fireWake()
        scheduler.advance(to: 60)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.native60)
        XCTAssertEqual(backend.calls.filter { $0.hasPrefix("setMode") }, ["setMode 1 2560x1440@60"])
    }

    func testResolutionAndRefreshAreChosenIndependently() throws {
        backend.add(1, uuid: Fixture.directUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        func option(hidpi: Bool, width: Int) throws -> ResolutionOption {
            try XCTUnwrap(ModeGrouping.groups(modes: Fixture.modes, current: nil, target: nil, showAll: true)
                .flatMap(\.options).first { $0.isHiDPI == hidpi && $0.width == width })
        }

        // New size, same rate: 75 Hz target is kept.
        try engine.selectResolution(option(hidpi: false, width: 2560), for: display1)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.native75)

        // New rate, same size.
        let sixty = try XCTUnwrap(RefreshRateOptions.options(for: option(hidpi: false, width: 2560), current: nil, target: nil).first { $0.rate == 60 })
        try engine.selectRefresh(sixty, for: display1)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.native60)
        XCTAssertEqual(engine.config.target(forUUID: Fixture.directUUID)?.refreshRate, 60)
        XCTAssertEqual(engine.config.target(forUUID: Fixture.directUUID)?.hidpi, false)

        // A size without 60 Hz falls back to its highest rate.
        try engine.selectResolution(option(hidpi: true, width: 1280), for: display1)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.hidpi720)
        let saved = try XCTUnwrap(try onDisk().target(forUUID: Fixture.directUUID))
        XCTAssertEqual([saved.width, saved.height], [1280, 720])
        XCTAssertTrue(saved.hidpi)
        XCTAssertEqual(saved.refreshRate, 75)
    }

    func testUserColorSelectionUpdatesTargetAndApplies() throws {
        backend.add(1, uuid: Fixture.directUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        try engine.selectColor(Fixture.ycbcr75, for: display1)
        let saved = try XCTUnwrap(try onDisk().target(forUUID: Fixture.directUUID))
        XCTAssertEqual(saved.colorMode, "YCbCr444LimitedRange")
        XCTAssertEqual(backend.states[1]?.color, Fixture.ycbcr75)
        events.fireWake()
        scheduler.advance(to: 30)
        XCTAssertEqual(backend.states[1]?.color, Fixture.ycbcr75, "not flipped back to RGB")
    }

    func testUpdatingUnconfiguredDisplayCreatesTargetFromCurrentMode() throws {
        backend.add(1, uuid: Fixture.directUUID)
        backend.add(2, uuid: Fixture.adapterUUID, color: Fixture.ycbcr75)
        try makeEngine(Fixture.config([Fixture.target()]))
        let adapter = backend.externalDisplays().first { $0.displayID == 2 }!
        try engine.updateTarget(for: adapter) { $0.retrainOnConnect = true }
        let target = try XCTUnwrap(try onDisk().target(forUUID: Fixture.adapterUUID))
        XCTAssertEqual(target.summary, "2560x1440 HiDPI @75Hz RGBFullRange 8-bit SDR")
        XCTAssertTrue(target.retrainOnConnect)
        XCTAssertEqual(target.name, "Fake 2")
        XCTAssertEqual(try onDisk().displays.count, 2, "existing targets untouched")
    }

    func testSingleDisplayEditLeavesOtherTargetsAlone() throws {
        backend.add(1, uuid: Fixture.directUUID)
        backend.add(2, uuid: Fixture.adapterUUID)
        let other = Fixture.target(Fixture.adapterUUID, retrain: true)
        try makeEngine(Fixture.config([Fixture.target(), other]))
        try engine.updateTarget(for: display1) { $0.restoreGamma = false }
        XCTAssertEqual(try onDisk().target(forUUID: Fixture.adapterUUID), other)
        XCTAssertEqual(try onDisk().target(forUUID: Fixture.directUUID)?.restoreGamma, false)
    }

    func testGuardPausePersistsAndResumeReconciles() throws {
        backend.add(1, uuid: Fixture.directUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        try engine.setGuardEnabled(false)
        XCTAssertFalse(try onDisk().guardEnabled)
        XCTAssertFalse(engine.guardEnabled)

        backend.states[1]?.mode = Fixture.native75
        events.fire(1, [.setModeFlag])
        events.fire(1, [.addFlag])
        scheduler.advance(to: 30)
        XCTAssertEqual(backend.calls, [], "paused guard does nothing")

        try engine.setGuardEnabled(true)
        XCTAssertTrue(try onDisk().guardEnabled)
        scheduler.advance(to: 31)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.hidpi75)
    }

    func testPausedConfigStartsWithoutStartupPass() throws {
        backend.add(1, uuid: Fixture.directUUID, mode: Fixture.native75)
        try makeEngine(DisplayGuardConfig(guardEnabled: false, displays: [Fixture.target()]))
        scheduler.advance(to: 30)
        XCTAssertEqual(backend.calls, [])
        engine.applyAll()
        XCTAssertEqual(backend.calls, ["setMode 1 5120x2880@75", "restoreGamma"], "calibrate-now works while paused")
    }

    func testConfigHotReloadFromDisk() throws {
        backend.add(1, uuid: Fixture.directUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        var edited = Fixture.config([Fixture.target()])
        edited.displays[0].hidpi = false
        try edited.write(to: url)

        XCTAssertTrue(engine.reloadConfigFromDisk())
        XCTAssertEqual(engine.config, edited)
        scheduler.advance(to: 5)
        XCTAssertEqual(backend.states[1]?.mode, Fixture.native75)
        XCTAssertFalse(engine.reloadConfigFromDisk(), "unchanged file is a no-op")
    }

    func testInvalidConfigIsNeverOverwritten() throws {
        backend.add(1, uuid: Fixture.directUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        let broken = Data(#"{"displays": [ {"uuid": "oops"#.utf8)
        try broken.write(to: url)

        XCTAssertFalse(engine.reloadConfigFromDisk())
        XCTAssertNotNil(engine.configError)
        XCTAssertThrowsError(try engine.updateTarget(for: display1) { $0.restoreGamma = false })
        XCTAssertEqual(try Data(contentsOf: url), broken, "user's file untouched")

        try Fixture.config([Fixture.target()]).write(to: url)
        engine.reloadConfigFromDisk()
        XCTAssertNil(engine.configError)
        XCTAssertNoThrow(try engine.updateTarget(for: display1) { $0.restoreGamma = false })
    }

    func testSavesAreAtomicAndLeaveNoTempFiles() throws {
        backend.add(1, uuid: Fixture.directUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        for i in 0..<5 {
            try engine.updateTarget(for: display1) { $0.name = "renamed \(i)" }
        }
        XCTAssertEqual(try onDisk().displays[0].name, "renamed 4")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["config.json"])
    }

    func testMissingConfigFileIsCreatedOnFirstEdit() throws {
        backend.add(1, uuid: Fixture.directUUID)
        XCTAssertEqual(try DisplayGuardEngine.loadConfig(at: url), DisplayGuardConfig(displays: []))
        try makeEngine(DisplayGuardConfig(displays: []), write: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try engine.ensureConfigFile()
        XCTAssertEqual(try onDisk(), DisplayGuardConfig(displays: []))
    }

    func testRetrainButtonAndApplyingState() throws {
        backend.add(1, uuid: Fixture.directUUID)
        let executor = DeferredExecutor()
        try makeEngine(Fixture.config([Fixture.target(retrain: false)]), executor: executor)
        var finished = false
        engine.retrain(display1) { _ in finished = true }
        XCTAssertTrue(engine.isApplying)
        executor.runAll()
        XCTAssertFalse(engine.isApplying)
        XCTAssertTrue(finished)
        XCTAssertEqual(backend.calls, ["setColor 1 YCbCr444LimitedRange@75", "setColor 1 RGBFullRange@75", "restoreGamma"])
    }

    func testSnapshotsCarryTargets() throws {
        backend.add(1, uuid: Fixture.directUUID)
        backend.add(2, uuid: Fixture.adapterUUID)
        try makeEngine(Fixture.config([Fixture.target()]))
        let snapshots = engine.snapshots()
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots[0].target, Fixture.target())
        XCTAssertNil(snapshots[1].target)
        XCTAssertEqual(snapshots[0].modes, Fixture.modes)
    }
}

final class LoggingAndLockTests: XCTestCase {
    final class Capture: Logger {
        var lines: [String] = []
        func log(_ level: LogLevel, _ message: String) { lines.append("\(level.rawValue) \(message)") }
    }

    func testRingKeepsNewestEntriesAndForwardsEverything() {
        let capture = Capture()
        let ring = RingLogger(capacity: 3, forward: capture)
        for i in 1...5 { ring.info("line \(i)") }
        ring.debug("noise")
        XCTAssertEqual(ring.entries.map(\.message), ["line 3", "line 4", "line 5"])
        XCTAssertEqual(ring.entries.map(\.id), [2, 3, 4])
        XCTAssertEqual(capture.lines.count, 6, "stdout/log file still gets every line, debug included")
    }

    func testRingDefaultCapacityIs100AndNotifies() {
        let ring = RingLogger()
        var seen: [String] = []
        ring.onAppend = { seen.append($0.message) }
        for i in 0..<150 { ring.warn("w\(i)") }
        XCTAssertEqual(ring.entries.count, 100)
        XCTAssertEqual(ring.entries.first?.message, "w50")
        XCTAssertEqual(ring.entries.first?.level, .warn)
        XCTAssertEqual(seen.count, 150)
    }

    func testInstanceLockIsExclusive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("display-guard-lock-\(UUID().uuidString)/guard.lock")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var first = InstanceLock.acquire(at: url)
        XCTAssertNotNil(first)
        XCTAssertNil(InstanceLock.acquire(at: url), "second guard must not start")
        XCTAssertEqual(InstanceLock.holderPID(at: url), getpid())
        first = nil
        XCTAssertNotNil(InstanceLock.acquire(at: url), "released on close")
    }

    func testConfigDefaultsForNewFields() throws {
        let config = try DisplayGuardConfig.decode(Data(#"{"retryDelaysSeconds":[2]}"#.utf8))
        XCTAssertTrue(config.guardEnabled)
        XCTAssertEqual(config.displays, [])
        var edited = config
        edited.upsert(Fixture.target())
        edited.upsert(Fixture.target(retrain: true))
        XCTAssertEqual(edited.displays.count, 1)
        XCTAssertTrue(edited.displays[0].retrainOnConnect)
    }
}

final class SettingsTests: XCTestCase {
    private var dir: URL!
    private var url: URL!
    private var backend: FakeBackend!
    private var engine: DisplayGuardEngine!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("display-guard-settings-\(UUID().uuidString)")
        url = dir.appendingPathComponent("config.json")
        backend = FakeBackend()
        backend.add(1, uuid: Fixture.directUUID)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeEngine(_ config: DisplayGuardConfig) throws {
        try config.write(to: url)
        engine = DisplayGuardEngine(
            config: config, configURL: url, backend: backend, logger: RingLogger(),
            scheduler: FakeScheduler(), executor: InlineExecutor(), eventSource: nil,
            reconciler: Reconciler(backend: backend, logger: NullLogger())
        )
    }

    private func onDisk() throws -> DisplayGuardConfig { try DisplayGuardConfig.load(from: url) }

    func testLanguageIsPersisted() throws {
        try makeEngine(Fixture.config([Fixture.target()]))
        try engine.setLanguage(.ja)
        XCTAssertEqual(try onDisk().language, .ja)
        XCTAssertEqual(engine.config.language, .ja)
    }

    func testRetryDelaysAreValidatedSortedAndApplied() throws {
        try makeEngine(Fixture.config([Fixture.target()]))
        try engine.setRetryDelays([6, 2])
        XCTAssertEqual(try onDisk().retryDelaysSeconds, [2, 6])
        XCTAssertEqual(engine.coordinator.config.sortedRetryDelays, [2, 6], "next bursts use the new delays")
        XCTAssertThrowsError(try engine.setRetryDelays([]))
        XCTAssertThrowsError(try engine.setRetryDelays([700]))
        XCTAssertEqual(try onDisk().retryDelaysSeconds, [2, 6], "rejected edits never reach the file")
    }

    func testOfflineTargetCanBeEditedAndRemoved() throws {
        let offline = Fixture.target(Fixture.adapterUUID)
        try makeEngine(Fixture.config([Fixture.target(), offline]))
        try engine.updateConfiguredTarget(uuid: Fixture.adapterUUID.lowercased()) { $0.retrainOnConnect = true }
        XCTAssertEqual(try onDisk().target(forUUID: Fixture.adapterUUID)?.retrainOnConnect, true)

        try engine.removeTarget(uuid: Fixture.adapterUUID)
        XCTAssertEqual(try onDisk().displays.map(\.uuid), [Fixture.directUUID])
        XCTAssertNil(engine.config.target(forUUID: Fixture.adapterUUID))
        XCTAssertThrowsError(try engine.removeTarget(uuid: Fixture.adapterUUID))
        XCTAssertThrowsError(try engine.updateConfiguredTarget(uuid: Fixture.adapterUUID) { _ in })
    }

    @MainActor
    func testModelSwitchesLanguageInstantlyAndValidatesDelays() throws {
        try makeEngine(Fixture.config([Fixture.target()]))
        let model = AppModel(engine: engine, preferredLanguages: { ["fr-FR", "ja-JP"] })
        XCTAssertEqual(model.language, .ja, "system default follows the first supported preference")
        XCTAssertEqual(model.l10n[.quit], L10n.table(.quit).ja)

        model.setLanguage(.zhHans)
        XCTAssertEqual(model.language, .zhHans)
        XCTAssertEqual(model.l10n[.quit], L10n.table(.quit).zh)
        XCTAssertEqual(try onDisk().language, .zhHans)

        XCTAssertFalse(model.setRetryDelays(text: "1, nope"))
        XCTAssertEqual(try onDisk().retryDelaysSeconds, [1.5, 4.0, 8.0])
        XCTAssertTrue(model.setRetryDelays(text: "2, 5"))
        XCTAssertEqual(model.retryDelays, [2, 5])

        XCTAssertEqual(model.settingsRows.map(\.presence), [.online])
        model.removeDisplay(uuid: Fixture.directUUID)
        XCTAssertEqual(model.settingsRows.map(\.isConfigured), [false], "still listed as an unguarded online display")
        XCTAssertEqual(model.cards.first?.health, .unconfigured)
    }
}
