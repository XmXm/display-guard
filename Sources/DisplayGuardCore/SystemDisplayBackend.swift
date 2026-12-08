import AppKit
import CoreGraphics
import Foundation
import ObjectiveC
import QuartzCore

/// Real backend: public CoreGraphics for resolution/refresh and gamma, the CGS mode
/// table for HiDPI modes CG hides, and QuartzCore's `CADisplay` (via the ObjC
/// runtime) for the color encoding.
/// Needs no privacy permission.
public final class SystemDisplayBackend: DisplayBackend {
    public init() {}

    // MARK: Displays

    public func externalDisplays() -> [ExternalDisplay] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        let names = onMain { Self.screenNames() }
        return ids.prefix(Int(count)).compactMap { id in
            guard CGDisplayIsBuiltin(id) == 0, let uuid = uuid(for: id) else { return nil }
            return ExternalDisplay(displayID: id, uuid: uuid, name: names[id], isActive: CGDisplayIsActive(id) != 0)
        }
    }

    public func uuid(for displayID: UInt32) -> String? {
        guard let ref = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, ref) else { return nil }
        return string as String
    }

    private static func screenNames() -> [UInt32: String] {
        var names: [UInt32: String] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[number.uint32Value] = screen.localizedName
            }
        }
        return names
    }

    // MARK: CoreGraphics modes

    public func currentMode(of displayID: UInt32) -> DisplayMode? {
        CGDisplayCopyDisplayMode(displayID).map(Self.convert)
    }

    public func availableModes(of displayID: UInt32) -> [DisplayMode] {
        let visible = cgModes(displayID).map(Self.convert)
        let hidden = HiddenModes.hiddenHiDPIModes(
            records: CGSBridge.modeRecords(displayID),
            knownIDs: Set(visible.map(\.ioModeID))
        )
        return visible + hidden
    }

    public func setMode(_ mode: DisplayMode, on displayID: UInt32) throws {
        var config: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&config)
        guard err == .success, let config else {
            throw DisplayGuardError.backend("CGBeginDisplayConfiguration failed (\(err.rawValue))")
        }
        if mode.isHidden {
            // Re-check the id still describes this mode: CGS ids renumber when the table rebuilds.
            let still = HiddenModes.hiddenHiDPIModes(records: CGSBridge.modeRecords(displayID), knownIDs: [])
            guard still.contains(mode), let result = CGSBridge.configure(config, displayID: displayID, modeID: mode.ioModeID) else {
                CGCancelDisplayConfiguration(config)
                throw DisplayGuardError.backend("hidden mode \(mode) no longer offered by display \(displayID)")
            }
            guard result == 0 else {
                CGCancelDisplayConfiguration(config)
                throw DisplayGuardError.backend("CGSConfigureDisplayMode failed (\(result))")
            }
        } else {
            guard let cgMode = cgModes(displayID).first(where: { Self.convert($0) == mode }) else {
                CGCancelDisplayConfiguration(config)
                throw DisplayGuardError.backend("mode \(mode) no longer offered by display \(displayID)")
            }
            err = CGConfigureDisplayWithDisplayMode(config, displayID, cgMode, nil)
            guard err == .success else {
                CGCancelDisplayConfiguration(config)
                throw DisplayGuardError.backend("CGConfigureDisplayWithDisplayMode failed (\(err.rawValue))")
            }
        }
        err = CGCompleteDisplayConfiguration(config, .permanently)
        guard err == .success else {
            throw DisplayGuardError.backend("CGCompleteDisplayConfiguration failed (\(err.rawValue))")
        }
    }

    private func cgModes(_ displayID: UInt32) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode]) ?? []
    }

    private static func convert(_ mode: CGDisplayMode) -> DisplayMode {
        DisplayMode(
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            ioModeID: mode.ioDisplayModeID,
            usableForDesktop: mode.isUsableForDesktopGUI()
        )
    }

    // MARK: CADisplay color modes

    // CADisplay is a QuartzCore object: always touched on the main thread.

    public func currentColorMode(of displayID: UInt32) -> ColorMode? {
        onMain {
            guard let display = CADisplayBridge.display(for: displayID) else { return nil }
            CADisplayBridge.update(display)
            guard let mode = CADisplayBridge.object(display, "currentMode") else { return nil }
            return CADisplayBridge.colorMode(mode)
        }
    }

    public func availableColorModes(of displayID: UInt32) -> [ColorMode] {
        onMain {
            guard let display = CADisplayBridge.display(for: displayID) else { return [] }
            return CADisplayBridge.availableModeObjects(display).compactMap(CADisplayBridge.colorMode)
        }
    }

    public func setColorMode(_ mode: ColorMode, on displayID: UInt32) throws {
        try onMain { try Self.setColorModeOnMain(mode, on: displayID) }
    }

    private static func setColorModeOnMain(_ mode: ColorMode, on displayID: UInt32) throws {
        guard let display = CADisplayBridge.display(for: displayID) else {
            throw DisplayGuardError.backend("no CADisplay for display \(displayID)")
        }
        guard let object = CADisplayBridge.availableModeObjects(display).first(where: {
            CADisplayBridge.colorMode($0)?.id == mode.id
        }) else {
            throw DisplayGuardError.backend("CADisplay mode \(mode) no longer offered by display \(displayID)")
        }
        guard CADisplayBridge.setCurrentMode(display, object) else {
            throw DisplayGuardError.backend("CADisplay does not respond to setCurrentMode:")
        }
    }

    // MARK: Misc

    public func restoreColorSyncSettings() {
        CGDisplayRestoreColorSyncSettings()
    }

    public func sleep(_ seconds: Double) {
        Thread.sleep(forTimeInterval: seconds)
    }
}

/// Runs `body` on the main thread, synchronously. Safe because the main thread
/// never waits on the reconcile queue.
func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try body() }
    return try DispatchQueue.main.sync(execute: body)
}

/// Minimal, defensive ObjC-runtime access to QuartzCore's `CADisplay`.
/// Every selector is checked with `responds(to:)` before use so a changed OS
/// degrades to "CADisplay state unavailable" instead of crashing.
enum CADisplayBridge {
    static func displays() -> [NSObject] {
        guard let cls = NSClassFromString("CADisplay") as? NSObject.Type else { return [] }
        let selector = NSSelectorFromString("displays")
        guard cls.responds(to: selector) else { return [] }
        return (cls.perform(selector)?.takeUnretainedValue() as? [NSObject]) ?? []
    }

    static func display(for displayID: UInt32) -> NSObject? {
        displays().first { (value($0, "displayId") as? NSNumber)?.uint32Value == displayID }
    }

    static func availableModeObjects(_ display: NSObject) -> [NSObject] {
        (value(display, "availableModes") as? [NSObject]) ?? []
    }

    static func object(_ target: NSObject, _ key: String) -> NSObject? {
        value(target, key) as? NSObject
    }

    static func value(_ target: NSObject, _ key: String) -> Any? {
        guard target.responds(to: NSSelectorFromString(key)) else { return nil }
        return target.value(forKey: key)
    }

    static func colorMode(_ mode: NSObject) -> ColorMode? {
        guard let id = value(mode, "internalRepresentation") as? NSNumber,
              let width = value(mode, "width") as? NSNumber,
              let height = value(mode, "height") as? NSNumber,
              let refresh = value(mode, "refreshRate") as? NSNumber,
              let colorMode = value(mode, "colorMode") as? String else { return nil }
        return ColorMode(
            id: id.uint64Value,
            width: width.intValue,
            height: height.intValue,
            refreshRate: refresh.doubleValue,
            bitDepth: (value(mode, "bitDepth") as? NSNumber)?.intValue ?? 0,
            colorMode: colorMode,
            hdrMode: (value(mode, "hdrMode") as? String) ?? "SDR",
            isVRR: (value(mode, "isVRR") as? NSNumber)?.boolValue ?? false
        )
    }

    static func update(_ display: NSObject) {
        let selector = NSSelectorFromString("update")
        guard let imp = implementation(display, selector) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(imp, to: Fn.self)(display, selector)
    }

    static func setCurrentMode(_ display: NSObject, _ mode: NSObject) -> Bool {
        let selector = NSSelectorFromString("setCurrentMode:")
        guard let imp = implementation(display, selector) else { return false }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        unsafeBitCast(imp, to: Fn.self)(display, selector, mode)
        return true
    }

    private static func implementation(_ object: NSObject, _ selector: Selector) -> IMP? {
        guard object.responds(to: selector),
              let cls = object_getClass(object),
              let method = class_getInstanceMethod(cls, selector) else { return nil }
        return method_getImplementation(method)
    }
}
