// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation

/// One harness per bot, held by the harness itself.
///
/// The app's coordinator already starts one runtime per bot, but only for the
/// processes it knows about. A host that crashes or is killed leaves its
/// harness running in its own process group, and a fast relaunch can start a
/// new one before the old one has stopped. The harness child therefore takes
/// this lock before it prepares anything and keeps the descriptor open through
/// `execv`, so the kernel holds it for as long as the harness, or anything it
/// started, is alive.
public enum AgentRuntimeLock {
    public struct Refusal: LocalizedError {
        public var errorDescription: String? { "This bot is already running in another process." }
    }

    /// Returns the open descriptor. Callers must not close it before `execv`.
    ///
    /// A holder is stopped only when its process group is still led by a
    /// process working inside this bot's workspace, which is what a harness left
    /// behind looks like. Anything else is refused and never signalled.
    public static func acquire(layout: AgentStorageLayout, grace: TimeInterval = 3) throws -> Int32 {
        let path = layout.runtime.appendingPathComponent("harness.lock").path
        // The harness inherits this descriptor, so it is read-only: the bot
        // cannot rewrite which group the next start would stop.
        let descriptor = open(path, O_RDONLY | O_CREAT | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            if !lock(descriptor) {
                guard let group = recordedGroup(descriptor),
                      leads(group, inside: layout.workspace) else { throw Refusal() }
                guard stop(group, signal: SIGTERM, until: descriptor, within: grace)
                        || stop(group, signal: SIGKILL, until: descriptor, within: grace) else { throw Refusal() }
            }
            let writer = open(path, O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC)
            let record = Data("\(getpgrp())\n".utf8)
            let written = writer >= 0 ? record.withUnsafeBytes { write(writer, $0.baseAddress, record.count) } : -1
            if writer >= 0 { close(writer) }
            guard written == record.count else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    /// Waits up to `timeout` for a stopped bot's harness, and anything it started, to end, which shows as its lock
    /// being let go. Windows keeps a folder in use until then, so deleting a bot waits for it. It sleeps between
    /// tries rather than blocking: a host that runs harnesses itself lets go of the lock on its own queue. Whether it
    /// ended in time; a bot that never ran has nothing to wait for.
    @discardableResult
    public static func released(layout: AgentStorageLayout, timeout: TimeInterval) async -> Bool {
        let descriptor = open(layout.runtime.appendingPathComponent("harness.lock").path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return true }
        defer { close(descriptor) }
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if lock(descriptor) {
                _ = flock(descriptor, LOCK_UN)
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        } while Date() < deadline
        return false
    }

    private static func lock(_ descriptor: Int32) -> Bool { flock(descriptor, LOCK_EX | LOCK_NB) == 0 }

    private static func recordedGroup(_ descriptor: Int32) -> pid_t? {
        var buffer = [UInt8](repeating: 0, count: 32)
        let count = pread(descriptor, &buffer, buffer.count, 0)
        guard count > 0,
              let group = pid_t(String(decoding: buffer[..<count], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)),
              group > 1, group != getpgrp() else { return nil }
        return group
    }

    private static func leads(_ group: pid_t, inside workspace: URL) -> Bool {
        guard getpgid(group) == group else { return false }
        guard let directory = currentDirectory(of: group) else { return false }
        // Foundation's symlink resolution drops /private; the kernel reports it.
        guard let resolved = realpath(workspace.path, nil) else { return false }
        let root = String(cString: resolved)
        free(resolved)
        return directory == root || directory.hasPrefix(root + "/")
    }

    private static func stop(_ group: pid_t, signal: Int32, until descriptor: Int32, within grace: TimeInterval) -> Bool {
        kill(-group, signal)
        let deadline = Date().addingTimeInterval(grace)
        repeat {
            if lock(descriptor) { return true }
            usleep(50_000)
        } while Date() < deadline
        return lock(descriptor)
    }
}
