import AppKit
import Combine
import DisplayGuardCore
import SwiftUI

/// Pure frame placement for the menu bar panel, flush against the status bar.
enum PanelLayout {
    static let horizontalEdgeInset: CGFloat = 6
    static let bottomEdgeInset: CGFloat = 8
    static let minimumHeight: CGFloat = 120

    /// Places a panel of `contentSize` directly beneath `anchor` (the status
    /// bar item's window frame in screen coordinates), with zero vertical gap,
    /// clamped horizontally and vertically to `visibleFrame`.
    static func frame(contentSize: CGSize, anchor: NSRect, visibleFrame: NSRect) -> NSRect {
        let width = ceil(contentSize.width)
        let topY = anchor.minY
        let availableHeight = max(minimumHeight, topY - visibleFrame.minY - bottomEdgeInset)
        let height = min(ceil(contentSize.height), availableHeight)

        let minX = visibleFrame.minX + horizontalEdgeInset
        let maxX = max(minX, visibleFrame.maxX - width - horizontalEdgeInset)
        let x = min(max(anchor.minX, minX), maxX)
        let y = topY - height
        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }
}

/// Borderless panel that can take key focus (active Switch blue, text selection,
/// Escape to dismiss) without activating the app or pulling Settings forward.
private final class MenuBarPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Opaque surface around `PanelView`: flat top flush with the menu bar, rounded
/// bottom corners, hairline edge border, and live content-size reporting.
private struct PanelSurface: View {
    @ObservedObject var model: AppModel
    let onSizeChange: (CGSize) -> Void

    private static let shape = UnevenRoundedRectangle(
        topLeadingRadius: 0,
        bottomLeadingRadius: 10,
        bottomTrailingRadius: 10,
        topTrailingRadius: 0,
        style: .continuous
    )

    var body: some View {
        PanelView(model: model)
            .clipShape(Self.shape)
            .overlay(
                Self.shape
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            )
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { onSizeChange(proxy.size) }
                        .onChange(of: proxy.size) { _, newSize in onSizeChange(newSize) }
                }
            )
    }
}

/// Owns the `NSStatusItem` and the opaque borderless `NSPanel` that replaces
/// SwiftUI's `MenuBarExtra(.window)`, avoiding system glass translucency,
/// floating gap, and stale expanded height on collapse.
@MainActor
final class MenuBarPanelController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private let panel: MenuBarPanel
    private let hostingView: NSHostingView<PanelSurface>

    private var cancellables: Set<AnyCancellable> = []
    private var globalMouseMonitor: Any?
    private var menuObservers: [NSObjectProtocol] = []
    private var isMenuTracking = false
    private var lastAnchor: NSRect?
    private var lastVisibleFrame: NSRect?
    private var measuredSize: CGSize = .zero

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.panel = MenuBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 330, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        var sizeHandler: ((CGSize) -> Void)?
        self.hostingView = NSHostingView(rootView: PanelSurface(model: model, onSizeChange: { size in
            sizeHandler?(size)
        }))
        super.init()

        sizeHandler = { [weak self] size in
            MainActor.assumeIsolated { self?.contentSizeDidChange(size) }
        }
        model.onDismissPanel = { [weak self] in
            self?.close()
        }

        configureStatusItem()
        configurePanel()
        observeModel()
        observeMenus()
    }

    func open() {
        model.refresh()
        captureAnchor()
        hostingView.layoutSubtreeIfNeeded()
        let size = currentContentSize()
        applyFrame(for: size)
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.invalidateShadow()
        installGlobalMonitor()
        syncButtonHighlight()
    }

    func close() {
        removeGlobalMonitor()
        if panel.isVisible {
            panel.orderOut(nil)
        }
        syncButtonHighlight()
    }

    func toggle() {
        if panel.isVisible {
            close()
        } else {
            open()
        }
    }

    func invalidate() {
        close()
        for observer in menuObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        menuObservers.removeAll()
        cancellables.removeAll()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    // MARK: Setup

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        updateStatusIcon()
    }

    private func configurePanel() {
        panel.delegate = self
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.animationBehavior = .none
        // Clear outer window solely for crisp rounded bottom corners; PanelView itself is 100% opaque.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Report intrinsic content size without installing min/max window constraints,
        // so applyFrame grows/shrinks strictly downward from the status bar.
        hostingView.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hostingView
        panel.onCancel = { [weak self] in
            self?.close()
        }
    }

    private func observeModel() {
        model.$status
            .combineLatest(model.$language)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                self?.updateStatusIcon()
            }
            .store(in: &cancellables)
    }

    private func observeMenus() {
        let center = NotificationCenter.default
        menuObservers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isMenuTracking = true }
        })
        menuObservers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isMenuTracking = false
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.panel.isVisible, !self.isMenuTracking else { return }
                    if !self.panel.isKeyWindow {
                        self.close()
                    }
                }
            }
        })
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let label = "DisplayGuard: \(model.l10n.status(model.status))"
        let image = NSImage(systemSymbolName: model.status.symbol, accessibilityDescription: label)
        image?.isTemplate = true
        button.image = image
        button.setAccessibilityLabel(label)
    }

    // MARK: Actions & Dismissal

    @objc private func statusItemClicked(_ sender: AnyObject?) {
        toggle()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isMenuTracking, !isClickingStatusButton() else { return }
        close()
    }

    private func isClickingStatusButton() -> Bool {
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDown || event.type == .rightMouseDown else {
            return false
        }
        return statusItem.button?.window?.frame.contains(NSEvent.mouseLocation) == true
    }

    private func installGlobalMonitor() {
        removeGlobalMonitor()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible, !self.isMenuTracking else { return }
                let point = NSEvent.mouseLocation
                if self.panel.frame.contains(point) { return }
                if let buttonWindow = self.statusItem.button?.window, buttonWindow.frame.contains(point) { return }
                self.close()
            }
        }
    }

    private func removeGlobalMonitor() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
    }

    private func syncButtonHighlight() {
        let visible = panel.isVisible
        statusItem.button?.highlight(visible)
        // Re-apply after mouseUp finishes so the status item stays highlighted while open.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusItem.button?.highlight(self.panel.isVisible)
        }
    }

    // MARK: Geometry

    private func captureAnchor() {
        guard let buttonWindow = statusItem.button?.window else { return }
        lastAnchor = buttonWindow.frame
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        lastVisibleFrame = screen?.visibleFrame
    }

    private func currentContentSize() -> CGSize {
        let fitting = hostingView.fittingSize
        if fitting.width > 0, fitting.height > 0 {
            return fitting
        }
        return measuredSize
    }

    private func contentSizeDidChange(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        measuredSize = size
        guard panel.isVisible else { return }
        applyFrame(for: size)
    }

    private func applyFrame(for size: CGSize) {
        guard size.width > 0, size.height > 0,
              let anchor = lastAnchor,
              let visibleFrame = lastVisibleFrame else { return }
        let frame = PanelLayout.frame(contentSize: size, anchor: anchor, visibleFrame: visibleFrame)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
    }

    // MARK: Testing Hooks

    var isPanelVisible: Bool { panel.isVisible }
    var panelFrame: NSRect { panel.frame }
    var panelContentView: NSView { hostingView }
    var statusAnchorFrame: NSRect? { statusItem.button?.window?.frame }
}
