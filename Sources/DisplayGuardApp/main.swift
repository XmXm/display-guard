import AppKit
import DisplayGuardCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var panelController: MenuBarPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let model = AppModel.live()
        self.model = model
        self.panelController = MenuBarPanelController(model: model)
    }

    func applicationWillTerminate(_ notification: Notification) {
        panelController?.invalidate()
        model?.engine.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            panelController?.open()
        }
        return true
    }

    /// Provides standard Cmd+C/V/X/A/Z/W/Q responder actions for Settings fields
    /// and selectable log text when running without a SwiftUI `App` scene.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit DisplayGuard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }
}

enum SingleInstance {
    static let bundleIdentifier = "io.github.xmxm.display-guard"
    /// Held for the life of the process.
    private static var lock: InstanceLock?

    /// Takes the guard lock shared with `display-guard daemon`; if another guard
    /// holds it, brings an already running app forward and returns false.
    static func claim() -> Bool {
        if let acquired = InstanceLock.acquire() {
            lock = acquired
            return true
        }
        let holder = InstanceLock.holderPID().map { "pid \($0)" } ?? "unknown pid"
        print("DisplayGuard: another guard is already running (\(holder)); exiting")
        let me = ProcessInfo.processInfo.processIdentifier
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { $0.processIdentifier != me }?
            .activate()
        return false
    }
}

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--snapshot") {
    // Developer aid: render the panel offscreen (light + dark) without touching displays.
    let dir = index + 1 < arguments.count ? arguments[index + 1] : NSTemporaryDirectory()
    MainActor.assumeIsolated { PanelSnapshot.render(to: URL(fileURLWithPath: dir)) }
    exit(0)
}

guard SingleInstance.claim() else { exit(0) }
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
