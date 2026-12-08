@testable import DisplayGuardApp
@testable import DisplayGuardCore
import XCTest

/// Records scripts instead of running them; optionally fails like osascript would.
final class RecordingRunner: PrivilegedRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [String] = []
    let failure: HiDPIOverrideError?
    let onRun: (() -> Void)?

    init(failure: HiDPIOverrideError? = nil, onRun: (() -> Void)? = nil) {
        self.failure = failure
        self.onRun = onRun
    }

    var recorded: [String] {
        lock.lock()
        defer { lock.unlock() }
        return scripts
    }

    func run(script: String) throws {
        lock.lock()
        scripts.append(script)
        lock.unlock()
        onRun?()
        if let failure { throw failure }
    }
}

final class HiDPIOverrideTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("display-guard-overrides-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private var target: HiDPIOverrideTarget { HiDPIOverrideTarget(vendorID: 0x1234, productID: 0xABCD, root: root) }

    private func entry(_ width: Int, _ height: Int, suffix: [UInt8] = []) -> Data {
        HiDPIOverride.encode(LogicalResolution(width: width / 2, height: height / 2), suffix: Data(suffix))
    }

    private func install(_ plist: [String: Any]) throws {
        try FileManager.default.createDirectory(at: target.directoryURL, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: target.fileURL)
    }

    func testPathsUseLowercaseHexWithoutLeadingZeros() {
        XCTAssertEqual(target.vendorHex, "1234")
        XCTAssertEqual(target.productHex, "abcd")
        XCTAssertEqual(target.fileURL.path, root.path + "/DisplayVendorID-1234/DisplayProductID-abcd")
        XCTAssertEqual(HiDPIOverrideTarget(vendorID: 0x0ABC, productID: 0x00F1).vendorHex, "abc", "no leading zeros")
        XCTAssertEqual(HiDPIOverrideTarget(vendorID: 0x0ABC, productID: 0x00F1).productHex, "f1")
        XCTAssertEqual(HiDPIOverrideTarget.defaultRoot.path, "/Library/Displays/Contents/Resources/Overrides")
    }

    func testDecodesEightAndSixteenByteEntries() {
        let entries = [
            entry(5120, 2880),
            entry(4480, 2520, suffix: [0, 0, 0, 1, 0, 0x20, 0, 0]),
            entry(5120, 2880), // duplicate
            Data([0, 0, 1]), // too short
        ]
        XCTAssertEqual(HiDPIOverride.decode(entries: entries), [
            LogicalResolution(width: 2560, height: 1440),
            LogicalResolution(width: 2240, height: 1260),
        ])
        XCTAssertEqual(entry(5120, 2880), Data([0x00, 0x00, 0x14, 0x00, 0x00, 0x00, 0x0B, 0x40]), "big endian, as macOS stores it")
    }

    func testPresetsFollowPanelAspect() {
        XCTAssertEqual(HiDPIOverride.presets(nativePixelWidth: 2560, nativePixelHeight: 1440).map(\.description),
                       ["2560×1440", "2304×1296", "2048×1152", "1920×1080", "1600×900", "1280×720"])
        let ultrawide = HiDPIOverride.presets(nativePixelWidth: 3440, nativePixelHeight: 1440)
        XCTAssertEqual(ultrawide.first, LogicalResolution(width: 3440, height: 1440))
        for size in ultrawide + HiDPIOverride.presets(nativePixelWidth: 1920, nativePixelHeight: 1080) {
            XCTAssertTrue(size.isValid, "\(size)")
        }
        XCTAssertTrue(ultrawide.allSatisfy { abs(Double($0.width) / Double($0.height) - 3440.0 / 1440.0) < 0.01 })
        XCTAssertEqual(HiDPIOverride.presets(nativePixelWidth: 0, nativePixelHeight: 0), [])
    }

    func testParsesAndValidatesCustomSizes() throws {
        for text in ["2240x1260", "2240×1260", " 2240 X 1260 "] {
            XCTAssertEqual(try LogicalResolution.parse(text), LogicalResolution(width: 2240, height: 1260), text)
        }
        for text in ["2241x1260", "2240x1261", "600x480", "640x400", "8000x2000", "2240x", "abc", "2240x1260x2", "-2240x1260"] {
            XCTAssertThrowsError(try LogicalResolution.parse(text), text)
        }
    }

    func testMergeDeduplicatesLargestFirst() {
        let merged = HiDPIOverride.merge(
            [LogicalResolution(width: 1920, height: 1080), LogicalResolution(width: 2560, height: 1440)],
            [LogicalResolution(width: 2240, height: 1260), LogicalResolution(width: 1920, height: 1080)]
        )
        XCTAssertEqual(merged.map(\.description), ["2560×1440", "2240×1260", "1920×1080"])
    }

    func testStatusReadsInstalledOverride() throws {
        XCTAssertFalse(try HiDPIOverride.status(for: target).installed)
        try install(["scale-resolutions": [entry(5120, 2880), entry(4096, 2304)]])
        let status = try HiDPIOverride.status(for: target)
        XCTAssertTrue(status.installed)
        XCTAssertEqual(status.entryCount, 2)
        XCTAssertEqual(status.resolutions.map(\.description), ["2560×1440", "2048×1152"])
    }

    func testInstallKeepsExistingKeysAndEntriesByteForByte() throws {
        let flagged = entry(5120, 2880, suffix: [0, 0, 0, 1, 0, 0x20, 0, 0])
        let odd = Data([0, 0, 0, 3, 0, 0, 0, 5]) // odd pixels: not a valid HiDPI size, kept as is
        try install(["DisplayProductName": "Custom name", "DisplayVendorID": 4660, "scale-resolutions": [flagged, odd]])

        let plan = try HiDPIOverride.planInstall(target: target, adding: [LogicalResolution(width: 2240, height: 1260)])
        XCTAssertEqual(plan.action, .install)
        XCTAssertEqual(plan.added, [LogicalResolution(width: 2240, height: 1260)])
        let data = try XCTUnwrap(plan.plistXML?.data(using: .utf8))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["DisplayProductName"] as? String, "Custom name")
        XCTAssertEqual(plist["DisplayVendorID"] as? Int, 4660)
        XCTAssertEqual(plist["DisplayProductID"] as? Int, 0xABCD, "added when missing")
        let entries = try XCTUnwrap(plist["scale-resolutions"] as? [Data])
        XCTAssertEqual(entries.first, flagged, "existing entry untouched")
        XCTAssertEqual(entries[1], entry(4480, 2520, suffix: [0, 0, 0, 1, 0, 0x20, 0, 0]), "new entry copies the existing format")
        XCTAssertEqual(entries.last, odd)
    }

    func testEnableMergesPresetsAndSkipsWhenNothingIsNew() throws {
        let plan = try HiDPIOverride.planEnable(target: target, modes: Fixture.modes)
        XCTAssertEqual(plan.resolutions.count, 6)
        XCTAssertEqual(plan.added.count, 6)

        try install(["scale-resolutions": HiDPIOverride.presets(nativePixelWidth: 2560, nativePixelHeight: 1440).map {
            HiDPIOverride.encode($0, suffix: Data())
        }])
        XCTAssertEqual(try HiDPIOverride.planEnable(target: target, modes: Fixture.modes).added, [])
        XCTAssertThrowsError(try HiDPIOverride.planEnable(target: target, modes: [Fixture.hidpi75]), "needs a 1x mode for the native size")
    }

    func testInstallScriptIsAtomicInPlaceAndInjectionFree() throws {
        let plan = try HiDPIOverride.planInstall(target: target, adding: [LogicalResolution(width: 2240, height: 1260)])
        let script = plan.script
        let dir = target.directoryURL.path
        XCTAssertTrue(script.contains("dir='\(dir)'"))
        XCTAssertTrue(script.contains("/usr/bin/mktemp \"$dir/.DisplayProductID-abcd.XXXXXX\""), "temp file next to the target")
        XCTAssertTrue(script.contains("/bin/mv -f \"$tmp\" \"$dir/DisplayProductID-abcd\""))
        XCTAssertTrue(script.contains("/usr/sbin/chown root:wheel \"$tmp\""))
        XCTAssertTrue(script.contains("/bin/chmod 644 \"$tmp\""))
        XCTAssertFalse(script.contains("/tmp/"), "never staged in /tmp")
        XCTAssertFalse(script.contains("rm -rf"))

        let payload = try XCTUnwrap(plan.plistXML.map { Data($0.utf8).base64EncodedString() })
        XCTAssertTrue(script.contains("'\(payload)'"))
        XCTAssertTrue(payload.allSatisfy { $0.isLetter || $0.isNumber || "+/=".contains($0) })
        let scriptWithoutPayload = script.replacingOccurrences(of: payload, with: "")
        XCTAssertFalse(scriptWithoutPayload.contains("`"))
    }

    func testRemoveTouchesOnlyOneRegularFile() throws {
        let plan = try HiDPIOverride.planRemove(target: target)
        XCTAssertEqual(plan.action, .remove)
        XCTAssertTrue(plan.script.contains("f='\(target.fileURL.path)'"))
        XCTAssertTrue(plan.script.contains("[ ! -f \"$f\" ] || [ -L \"$f\" ] || /bin/rm -f \"$f\""))
        XCTAssertFalse(plan.script.contains("-r"))
        XCTAssertFalse(plan.script.contains("*"))
    }

    func testUnsafeIdentifiersAndSizesAreRejected() {
        let quoted = HiDPIOverrideTarget(vendorID: 0x1234, productID: 0xABCD, root: URL(fileURLWithPath: "/tmp/evil dir'"))
        XCTAssertThrowsError(try HiDPIOverride.planRemove(target: quoted))
        XCTAssertThrowsError(try HiDPIOverride.planInstall(target: quoted, adding: []))
        XCTAssertThrowsError(try HiDPIOverride.planInstall(target: target, adding: [LogicalResolution(width: 2241, height: 1260)]))
        XCTAssertFalse(HiDPIOverride.isSafePath("/Library/Displays/../etc"))
        XCTAssertTrue(HiDPIOverride.isSafePath(HiDPIOverrideTarget.defaultRoot.path))
    }

    func testAppleScriptEscapingAndErrors() {
        XCTAssertEqual(HiDPIOverride.appleScript(for: #"echo "a\b""#), #"do shell script "echo \"a\\b\"" with administrator privileges"#)
        XCTAssertEqual(HiDPIOverride.error(fromOsascript: "0:220: execution error: User canceled. (-128)"), .cancelled)
        XCTAssertEqual(HiDPIOverride.error(fromOsascript: "execution error: mv: Permission denied (1)\n"),
                       .failed("execution error: mv: Permission denied (1)"))
    }

    func testExecuteHandsTheScriptToTheRunner() throws {
        let runner = RecordingRunner()
        let plan = try HiDPIOverride.planRemove(target: target)
        try HiDPIOverride.execute(plan, runner: runner)
        XCTAssertEqual(runner.recorded, [plan.script])
    }

    @MainActor
    func testModelRunsHiDPIChangesAndStaysQuietOnCancel() async throws {
        let backend = FakeBackend()
        backend.add(1, uuid: Fixture.directUUID)
        let configURL = root.appendingPathComponent("config.json")
        let engine = DisplayGuardEngine(
            config: Fixture.config([Fixture.target()]), configURL: configURL, backend: backend, logger: RingLogger(),
            scheduler: FakeScheduler(), executor: InlineExecutor(), eventSource: nil,
            reconciler: Reconciler(backend: backend, logger: NullLogger())
        )
        let target = self.target
        let status: (ExternalDisplay) -> HiDPIOverrideStatus? = { _ in try? HiDPIOverride.status(for: target) }
        let display = try XCTUnwrap(backend.externalDisplays().first)
        let backups = root.appendingPathComponent("backups")

        func waitUntilIdle(_ model: AppModel) async throws {
            for _ in 0..<200 where model.hidpiBusy {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertFalse(model.hidpiBusy)
        }

        let runner = RecordingRunner()
        let model = AppModel(engine: engine, preferredLanguages: { ["en"] }, hidpiStatus: status, hidpiRunner: runner, hidpiBackupDirectory: backups)
        XCTAssertEqual(model.hidpi[display.uuid]?.installed, false)
        model.enableHiDPI(for: display)
        try await waitUntilIdle(model)
        XCTAssertEqual(runner.recorded.count, 1)
        XCTAssertTrue(model.hidpiNeedsReconnect)
        XCTAssertNil(model.notice)

        XCTAssertFalse(model.addHiDPI("2241x1260", for: display), "invalid sizes never reach the runner")
        XCTAssertEqual(runner.recorded.count, 1)

        let cancelling = RecordingRunner(failure: .cancelled)
        let quiet = AppModel(engine: engine, preferredLanguages: { ["en"] }, hidpiStatus: status, hidpiRunner: cancelling, hidpiBackupDirectory: backups)
        XCTAssertTrue(quiet.addHiDPI("2240x1260", for: display))
        try await waitUntilIdle(quiet)
        XCTAssertEqual(cancelling.recorded.count, 1)
        XCTAssertNil(quiet.notice, "a dismissed password prompt is not an error")
        XCTAssertFalse(quiet.hidpiNeedsReconnect)

        let failing = RecordingRunner(failure: .failed("mv: Permission denied"))
        let loud = AppModel(engine: engine, preferredLanguages: { ["en"] }, hidpiStatus: status, hidpiRunner: failing, hidpiBackupDirectory: backups)
        loud.disableHiDPI(for: display)
        try await waitUntilIdle(loud)
        XCTAssertEqual(loud.notice, "HiDPI override update failed: mv: Permission denied")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path), "nothing installed, nothing to back up")

        try install(["scale-resolutions": [entry(5120, 2880)]])
        loud.refresh()
        let original = try Data(contentsOf: target.fileURL)
        let ok = AppModel(engine: engine, preferredLanguages: { ["en"] }, hidpiStatus: status, hidpiRunner: RecordingRunner(), hidpiBackupDirectory: backups)
        ok.disableHiDPI(for: display)
        try await waitUntilIdle(ok)
        let saved = try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(try Data(contentsOf: saved[0]), original)
    }

    func testExecuteBacksUpAnExistingOverrideFirst() throws {
        try install(["DisplayProductName": "Keep me", "scale-resolutions": [entry(5120, 2880)]])
        let original = try Data(contentsOf: target.fileURL)
        let backups = root.appendingPathComponent("Application Support/DisplayGuard/override-backups")
        let runner = RecordingRunner(onRun: {
            XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: backups.path))?.count, 1, "backup exists before the script runs")
        })
        let plan = try HiDPIOverride.planRemove(target: target)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path), "planning (and dry-run) never backs up")

        let backup = try XCTUnwrap(try HiDPIOverride.execute(plan, runner: runner, backupDirectory: backups, now: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(backup.lastPathComponent, "DisplayVendorID-1234-DisplayProductID-abcd-20270115T080000Z.plist")
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(runner.recorded, [plan.script])
    }

    func testNoBackupWithoutAnOverride() throws {
        let backups = root.appendingPathComponent("backups")
        let plan = try HiDPIOverride.planInstall(target: target, adding: [LogicalResolution(width: 2240, height: 1260)])
        XCTAssertNil(try HiDPIOverride.execute(plan, runner: RecordingRunner(), backupDirectory: backups))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path))
    }

    func testFailedBackupStopsTheChange() throws {
        try install(["scale-resolutions": [entry(5120, 2880)]])
        let blocker = root.appendingPathComponent("not-a-directory")
        try Data("x".utf8).write(to: blocker)
        let runner = RecordingRunner()
        XCTAssertThrowsError(try HiDPIOverride.execute(try HiDPIOverride.planRemove(target: target), runner: runner, backupDirectory: blocker))
        XCTAssertEqual(runner.recorded, [], "the privileged script never runs without a backup")
    }
}
