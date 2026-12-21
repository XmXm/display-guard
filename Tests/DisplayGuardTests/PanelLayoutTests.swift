@testable import DisplayGuardApp
import AppKit
import DisplayGuardCore
import XCTest

final class PanelLayoutTests: XCTestCase {
    private let visible = NSRect(x: 53, y: 0, width: 2507, height: 1410)

    func testPlacesPanelFlushBeneathStatusBarAndAlignedToAnchor() {
        let anchor = NSRect(x: 1847, y: 1410, width: 35, height: 30)
        let frame = PanelLayout.frame(contentSize: CGSize(width: 330, height: 336), anchor: anchor, visibleFrame: visible)

        XCTAssertEqual(frame.maxY, anchor.minY, "top edge must sit flush against the menu bar")
        XCTAssertEqual(frame.minX, anchor.minX)
        XCTAssertEqual(frame.width, 330)
        XCTAssertEqual(frame.height, 336)
    }

    func testClampsRightEdgeInsideVisibleFrame() {
        let anchor = NSRect(x: 2480, y: 1410, width: 35, height: 30)
        let frame = PanelLayout.frame(contentSize: CGSize(width: 330, height: 336), anchor: anchor, visibleFrame: visible)

        XCTAssertEqual(frame.maxX, visible.maxX - PanelLayout.horizontalEdgeInset)
        XCTAssertEqual(frame.maxY, anchor.minY)
    }

    func testClampsLeftEdgePastLeftDock() {
        let anchor = NSRect(x: 10, y: 1410, width: 35, height: 30)
        let frame = PanelLayout.frame(contentSize: CGSize(width: 330, height: 336), anchor: anchor, visibleFrame: visible)

        XCTAssertEqual(frame.minX, visible.minX + PanelLayout.horizontalEdgeInset)
        XCTAssertEqual(frame.maxY, anchor.minY)
    }

    func testResizeKeepsTopEdgePinnedToMenuBar() {
        let anchor = NSRect(x: 1847, y: 1410, width: 35, height: 30)
        let collapsed = PanelLayout.frame(contentSize: CGSize(width: 330, height: 336), anchor: anchor, visibleFrame: visible)
        let expanded = PanelLayout.frame(contentSize: CGSize(width: 330, height: 452), anchor: anchor, visibleFrame: visible)
        let recollapsed = PanelLayout.frame(contentSize: CGSize(width: 330, height: 336), anchor: anchor, visibleFrame: visible)

        XCTAssertEqual(collapsed.maxY, anchor.minY)
        XCTAssertEqual(expanded.maxY, anchor.minY)
        XCTAssertEqual(expanded.minY, collapsed.minY - 116)
        XCTAssertEqual(recollapsed, collapsed)
    }

    func testSecondaryDisplayCoordinatesAndHeightClamp() {
        let secondaryVisible = NSRect(x: -1920, y: 40, width: 1920, height: 500)
        let anchor = NSRect(x: -400, y: 540, width: 35, height: 30)
        let frame = PanelLayout.frame(contentSize: CGSize(width: 330, height: 700), anchor: anchor, visibleFrame: secondaryVisible)

        XCTAssertEqual(frame.maxY, anchor.minY)
        XCTAssertEqual(frame.height, 500 - PanelLayout.bottomEdgeInset)
        XCTAssertEqual(frame.minY, secondaryVisible.minY + PanelLayout.bottomEdgeInset)
        XCTAssertEqual(frame.minX, anchor.minX)
    }

    @MainActor
    func testLivePanelIsOpaqueFlushAndMatchesContentHeight() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["CI"] != nil || NSScreen.screens.isEmpty,
            "requires an interactive desktop session"
        )
        _ = NSApplication.shared
        let backend = FakeBackend()
        backend.add(1, uuid: Fixture.directUUID)
        backend.add(2, uuid: Fixture.adapterUUID)

        let config = Fixture.config([Fixture.target(Fixture.directUUID), Fixture.target(Fixture.adapterUUID)])
        let engine = DisplayGuardEngine(
            config: config,
            configURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("display-guard-panel-test.json"),
            backend: backend, logger: RingLogger(),
            scheduler: FakeScheduler(), executor: InlineExecutor(), eventSource: nil
        )
        let model = AppModel(engine: engine, preferredLanguages: { ["zh-Hans"] }, hidpiStatus: { _ in nil })
        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }

        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        controller.open()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))

        XCTAssertTrue(controller.isPanelVisible)
        let frame = controller.panelFrame
        let contentView = controller.panelContentView
        let fitting = contentView.fittingSize
        XCTAssertEqual(frame.width, 330, accuracy: 1)
        XCTAssertEqual(frame.height, ceil(fitting.height), accuracy: 1, "panel must hug content height with no extra top/bottom padding")
        if let anchor = controller.statusAnchorFrame {
            XCTAssertEqual(frame.maxY, anchor.minY, accuracy: 1, "panel top edge must sit flush beneath the status bar")
        }

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            contentView.window?.appearance = NSAppearance(named: appearanceName)
            contentView.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            guard let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
                XCTFail("failed to snapshot panel view")
                return
            }
            contentView.cacheDisplay(in: contentView.bounds, to: rep)
            let w = rep.pixelsWide
            let h = rep.pixelsHigh
            // Top corners are square (flush with menu bar) and interior is completely opaque.
            for (label, x, y) in [
                ("top-left", 2, 2),
                ("top-right", w - 3, 2),
                ("top-center", w / 2, 4),
                ("center", w / 2, h / 2),
                ("bottom-center", w / 2, h - 5),
            ] {
                let alpha = rep.colorAt(x: x, y: y)?.alphaComponent ?? -1
                XCTAssertEqual(alpha, 1.0, accuracy: 0.001, "\(appearanceName.rawValue) \(label) must be fully opaque")
            }
            // Bottom outer corner is clipped transparent for rounded bottom edge.
            let cornerAlpha = rep.colorAt(x: 0, y: h - 1)?.alphaComponent ?? -1
            XCTAssertEqual(cornerAlpha, 0.0, accuracy: 0.001, "\(appearanceName.rawValue) bottom-left corner should be rounded")
        }

        controller.close()
        XCTAssertFalse(controller.isPanelVisible)
    }
}
