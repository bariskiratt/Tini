import Foundation
import CoreAudio
import AppKit

/// Shared by routing, EQ and meters. A permission failure is terminal until
/// the user retries. Hardware churn only backs off the affected tap.
struct CaptureGate {
    private(set) var blocked = false
    private var cooldown: [String: TimeInterval] = [:]
    func allows(_ key: String, now: TimeInterval) -> Bool {
        !blocked && now >= (cooldown[key] ?? 0)
    }
    mutating func failed(_ key: String, error: AppTap.Failure, now: TimeInterval) {
        if error.isPermission { blocked = true }
        else { cooldown[key] = now + 3 }
    }
    mutating func reset() { blocked = false; cooldown.removeAll() }
}

/// Same user, same app, even when launched from two folders or with open -n.
/// Keep the descriptor open until exit. The kernel releases it after a crash.
enum InstanceLock {
    static func acquire(at url: URL) -> Int32? {
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    static func enter() -> Bool {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.baris.tini")
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { return false }
        guard acquire(at: folder.appendingPathComponent("instance.lock")) != nil else { return false }
        // Handles the first launch alongside a version predating the lock.
        let me = ProcessInfo.processInfo.processIdentifier
        return !NSRunningApplication.runningApplications(withBundleIdentifier: "com.baris.tini")
            .contains { $0.processIdentifier != me && !$0.isTerminated &&
                ($0.launchDate ?? .distantFuture) < (NSRunningApplication.current.launchDate ?? .distantPast) }
    }
}
