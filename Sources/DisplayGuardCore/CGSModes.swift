import CoreGraphics
import Foundation

// The CGS (SkyLight) mode-table layout and functions below follow the declarations
// published in Crisp (https://github.com/didriksg/Crisp, Crisp/Crisp-Bridging-Header.h
// and Crisp/Models/DisplayMode.swift), MIT License, Copyright (c) 2026 Didrik Galteland.
//
// Why: CGDisplayCopyAllDisplayModes hides GPU-scaled HiDPI variants (e.g. 2560x1440
// backed by 5120x2880) once a display has left them; the CGS mode table still lists
// them under the same mode numbers, and CGSConfigureDisplayMode can select them.

/// One entry of the CGS display mode table.
public struct CGSModeRecord: Equatable {
    /// Size the CGS description is requested with.
    public static let byteCount = 212
    /// Set on modes macOS will not use for the desktop.
    public static let unusableFlag: UInt32 = 0x4000_0000

    public var modeID: Int32
    public var flags: UInt32
    public var width: Int
    public var height: Int
    public var refreshRate: Double
    public var density: Float

    public init(modeID: Int32, flags: UInt32 = 0, width: Int, height: Int, refreshRate: Double, density: Float) {
        self.modeID = modeID
        self.flags = flags
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.density = density
    }

    /// Decodes a `CGSDisplayModeDescription`: modeNumber @0, flags @4, width @8,
    /// height @12, freq (UInt16 Hz) @190, density (Float) @208.
    public init?(bytes: UnsafeRawBufferPointer) {
        guard bytes.count >= Self.byteCount else { return nil }
        self.init(
            modeID: Int32(bitPattern: bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self)),
            flags: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
            width: Int(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self)),
            height: Int(bytes.loadUnaligned(fromByteOffset: 12, as: UInt32.self)),
            refreshRate: Double(bytes.loadUnaligned(fromByteOffset: 190, as: UInt16.self)),
            density: bytes.loadUnaligned(fromByteOffset: 208, as: Float.self)
        )
    }

    public var isUsable: Bool { flags & Self.unusableFlag == 0 }
}

public enum HiddenModes {
    /// Usable HiDPI (backing scale ≥ 1.5) CGS modes whose id CG did not return.
    public static func hiddenHiDPIModes(records: [CGSModeRecord], knownIDs: Set<Int32>) -> [DisplayMode] {
        records.compactMap { r in
            guard r.isUsable, r.density >= 1.5, r.width > 0, r.height > 0, !knownIDs.contains(r.modeID) else { return nil }
            return DisplayMode(
                width: r.width,
                height: r.height,
                pixelWidth: Int((Float(r.width) * r.density).rounded()),
                pixelHeight: Int((Float(r.height) * r.density).rounded()),
                refreshRate: r.refreshRate,
                ioModeID: r.modeID,
                usableForDesktop: true,
                isHidden: true
            )
        }
    }
}

/// Runtime-resolved CGS functions. Missing symbols (a future macOS) disable hidden
/// modes instead of preventing the binary from launching.
enum CGSBridge {
    private typealias CountFn = @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias DescribeFn = @convention(c) (UInt32, Int32, UnsafeMutableRawPointer, Int32) -> Int32
    private typealias ConfigureFn = @convention(c) (OpaquePointer, UInt32, Int32) -> Int32

    private static let handle = dlopen(nil, RTLD_NOW)
    private static let countModes: CountFn? = symbol("CGSGetNumberOfDisplayModes")
    private static let describeMode: DescribeFn? = symbol("CGSGetDisplayModeDescriptionOfLength")
    private static let configureMode: ConfigureFn? = symbol("CGSConfigureDisplayMode")

    private static func symbol<T>(_ name: String) -> T? {
        guard let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    static var canConfigure: Bool { configureMode != nil }

    static func modeRecords(_ displayID: UInt32) -> [CGSModeRecord] {
        guard let countModes, let describeMode else { return [] }
        var count: Int32 = 0
        guard countModes(displayID, &count) == 0, count > 0 else { return [] }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: CGSModeRecord.byteCount, alignment: 8)
        defer { buffer.deallocate() }
        var records: [CGSModeRecord] = []
        for index in 0..<count {
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            guard describeMode(displayID, index, buffer.baseAddress!, Int32(CGSModeRecord.byteCount)) == 0,
                  let record = CGSModeRecord(bytes: UnsafeRawBufferPointer(buffer)) else { continue }
            records.append(record)
        }
        return records
    }

    /// Must run between CGBeginDisplayConfiguration and CGCompleteDisplayConfiguration
    /// (the first argument is the configuration token, not a connection id).
    static func configure(_ config: CGDisplayConfigRef, displayID: UInt32, modeID: Int32) -> Int32? {
        configureMode?(config, displayID, modeID)
    }
}
