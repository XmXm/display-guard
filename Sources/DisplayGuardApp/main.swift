import AppKit
import DisplayGuardCore
import SwiftUI

struct DisplayGuardMenuApp: App {
    @StateObject private var model = AppModel.live()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(systemName: model.status.symbol)
                .accessibilityLabel("DisplayGuard: \(model.l10n.status(model.status))")
        }
        .menuBarExtraStyle(.window)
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
NSApplication.shared.setActivationPolicy(.accessory)
DisplayGuardMenuApp.main()
