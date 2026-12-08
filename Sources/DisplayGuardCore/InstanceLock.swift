import Darwin
import Foundation

/// Process-wide exclusive lock (flock) so only one guard runs per user: the menu
/// bar app and the CLI daemon share it. Released when the process exits.
public final class InstanceLock {
    public static var defaultURL: URL {
        DisplayGuardConfig.defaultURL.deletingLastPathComponent().appendingPathComponent("guard.lock")
    }

    private let fd: Int32
    public let url: URL

    private init(fd: Int32, url: URL) {
        self.fd = fd
        self.url = url
    }

    /// nil when another process (or another open handle) already holds it.
    public static func acquire(at url: URL = InstanceLock.defaultURL) -> InstanceLock? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        let pid = "\(getpid())\n"
        ftruncate(fd, 0)
        _ = pid.withCString { write(fd, $0, strlen($0)) }
        return InstanceLock(fd: fd, url: url)
    }

    /// PID written by the current holder, if any.
    public static func holderPID(at url: URL = InstanceLock.defaultURL) -> Int32? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
