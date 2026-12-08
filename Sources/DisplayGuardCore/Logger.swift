import Foundation

public enum LogLevel: String {
    case debug, info, warn, error
}

public protocol Logger: AnyObject {
    func log(_ level: LogLevel, _ message: String)
}

public extension Logger {
    func debug(_ message: String) { log(.debug, message) }
    func info(_ message: String) { log(.info, message) }
    func warn(_ message: String) { log(.warn, message) }
    func error(_ message: String) { log(.error, message) }
}

/// Line-buffered stdout logger with ISO8601 timestamps (launchd captures stdout).
public final class StdoutLogger: Logger {
    private let verbose: Bool
    private let timestamps: Bool
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    public init(verbose: Bool = false, timestamps: Bool = true) {
        self.verbose = verbose
        self.timestamps = timestamps
    }

    public func log(_ level: LogLevel, _ message: String) {
        if level == .debug && !verbose { return }
        let line = timestamps
            ? "\(formatter.string(from: Date())) [\(level.rawValue)] \(message)"
            : (level == .info ? message : "\(level.rawValue): \(message)")
        print(line)
        fflush(stdout)
    }
}

public final class NullLogger: Logger {
    public init() {}
    public func log(_ level: LogLevel, _ message: String) {}
}

public struct LogEntry: Equatable, Identifiable {
    public var id: Int
    public var date: Date
    public var level: LogLevel
    public var message: String

    public init(id: Int, date: Date, level: LogLevel, message: String) {
        self.id = id
        self.date = date
        self.level = level
        self.message = message
    }
}

/// Keeps the most recent entries in memory for the UI and forwards every entry to
/// another logger (stdout, which launchd writes to the log file). Thread-safe;
/// `onAppend` is delivered on the main queue.
public final class RingLogger: Logger {
    public let capacity: Int
    private let forward: Logger?
    private let clock: () -> Date
    private let lock = NSLock()
    private var buffer: [LogEntry] = []
    private var nextID = 0

    public var onAppend: ((LogEntry) -> Void)?

    public init(capacity: Int = 100, forward: Logger? = nil, clock: @escaping () -> Date = Date.init) {
        self.capacity = max(1, capacity)
        self.forward = forward
        self.clock = clock
    }

    /// Oldest first.
    public var entries: [LogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }

    public func log(_ level: LogLevel, _ message: String) {
        forward?.log(level, message)
        guard level != .debug else { return }
        lock.lock()
        let entry = LogEntry(id: nextID, date: clock(), level: level, message: message)
        nextID += 1
        buffer.append(entry)
        if buffer.count > capacity {
            buffer.removeFirst(buffer.count - capacity)
        }
        lock.unlock()
        if let onAppend {
            if Thread.isMainThread {
                onAppend(entry)
            } else {
                DispatchQueue.main.async { onAppend(entry) }
            }
        }
    }
}
