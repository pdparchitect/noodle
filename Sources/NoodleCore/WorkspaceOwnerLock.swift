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
import ProductIdentity

/// One process at a time owns a workspace folder: it alone writes its files and supervises its bots.
///
/// The kernel holds the lock for as long as the owner's descriptor is open, so it ends with the owner however that
/// process ends, and a stale file never keeps a workspace closed. The file also names the owner's process, so a
/// second launch can hand over to it instead of opening the workspace again.
public final class WorkspaceOwnerLock: @unchecked Sendable {
    public struct Held: LocalizedError {
        /// The process that owns the workspace, when it recorded one.
        public let owner: Int32?
        public var errorDescription: String? { "This workspace is already open in another \(ProductIdentity.current.name) process." }
    }

    private let lock = NSLock()
    private var descriptor: Int32

    public init(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("owner.lock").path
        let descriptor = open(path, O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let owner = Self.recordedOwner(descriptor)
            close(descriptor)
            throw Held(owner: owner)
        }
        let writer = open(path, O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC)
        let record = Data("\(ProcessInfo.processInfo.processIdentifier)\n".utf8)
        let written = writer >= 0 ? record.withUnsafeBytes { write(writer, $0.baseAddress, record.count) } : -1
        if writer >= 0 { close(writer) }
        guard written == record.count else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            close(descriptor)
            throw POSIXError(code)
        }
        self.descriptor = descriptor
    }

    deinit { release() }

    /// Lets the next process own the workspace. The file stays: removing it could race a launch that just opened it.
    public func release() {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    private static func recordedOwner(_ descriptor: Int32) -> Int32? {
        var buffer = [UInt8](repeating: 0, count: 32)
        let count = pread(descriptor, &buffer, buffer.count, 0)
        guard count > 0 else { return nil }
        return Int32(String(decoding: buffer[..<Int(count)], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
