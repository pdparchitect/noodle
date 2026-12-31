// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Containerization
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A file coming from a computer, kept to the size its computer said: host-side caps are authoritative, even if the guest
/// lies about metadata. Every host takes downloads through it, so none writes more than a file was said to have.
public final class FileOutput: Writer, @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int64
    private var count: Int64 = 0
    private var buffer = Data()
    private var handle: FileHandle?
    private var failure: Error?
    private let progress: @Sendable (Int64) -> Void
    private var lastUpdate = ContinuousClock.now
    public init(limit: Int64, url: URL? = nil, progress: @escaping @Sendable (Int64) -> Void = { _ in }) throws {
        self.limit = limit
        self.progress = progress
        if let url {
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                throw ComputerError("Cannot create the transfer file.")
            }
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
    }
    public func write(_ data: Data) throws {
        let update: Int64? = try lock.withLock {
            if let failure { throw failure }
            guard Int64(data.count) <= limit - count else {
                let error = ComputerError("Transfer exceeded its size limit."); failure = error; throw error
            }
            count += Int64(data.count)
            do { if let handle { try handle.write(contentsOf: data) } else { buffer.append(data) } }
            catch { failure = error; throw error }
            let now = ContinuousClock.now
            if count == limit || now - lastUpdate >= .milliseconds(100) {
                lastUpdate = now; return count
            }
            return nil
        }
        // Observers may cancel this output; never invoke them under its lock.
        if let update { progress(update) }
    }
    public func close() throws {} // Ownership stays with the operation until all I/O finishes.
    public func cancel() { lock.lock(); defer { lock.unlock() }; failure = CancellationError() }
    public func finish(expected: Int64? = nil) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        defer { try? handle?.close(); handle = nil }
        if let failure { throw failure }
        if let expected, expected != count { throw ComputerError("The file changed or the transfer was incomplete.") }
        return buffer
    }
    deinit { try? handle?.close() }
}
