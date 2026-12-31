// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Foundation
import Glibc

/// A file transfer's staged file handed from a client to a provider on the request's own connection, for Linux, where
/// the two may be separate accounts, each with a staging folder the other cannot open: noodled and ncomputerd or
/// nbrowserd as system services. The client opens its staged file (what goes to the provider, or a new empty file for
/// what comes back) and sends it with the request; the provider puts a copy in its own folder under the same
/// transfer, where it looks as when both share one, and copies what comes back into the client's file once answered.
/// On the Mac both apps share a folder.
public enum TransferHandover {
    /// The client's staged file at `payload`, open to send: the file itself when it goes to the provider, else a new
    /// empty one for what comes back. Nil when it cannot be opened.
    public static func open(_ payload: URL, toProvider: Bool) -> Int32? {
        let fd = toProvider ? Glibc.open(payload.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                            : Glibc.open(payload.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        return fd >= 0 ? fd : nil
    }

    /// Answers with `answer` once a client's `file` is at `payload`, in the provider's own folder, when it goes to the
    /// provider; otherwise copies what `answer` left at `payload` into `file`, unless `answered` says it failed. The
    /// transfer's folder goes either way. Says how many bytes went back, if any; `copy` copies whole files.
    public static func answer<Response>(file: Int32, payload: URL, toProvider: Bool, limit: Int64, copy: (Int32, Int32) throws -> Int64,
                                        answered: (Response) -> Bool,
                                        _ answer: () async -> Response) async throws -> (Response, Int64?) {
        defer { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
        if toProvider {
            let staged = Glibc.open(payload.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard staged >= 0 else { throw Failure("Cannot stage the file.") }
            defer { close(staged) }
            try clone(file, to: staged, limit: limit, copy: copy)
            return (await answer(), nil)
        }
        let response = await answer()
        guard answered(response) else { return (response, nil) }
        let staged = Glibc.open(payload.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard staged >= 0 else { throw Failure("The file to send back is missing.") }
        defer { close(staged) }
        return (response, try clone(staged, to: file, limit: limit, copy: copy))
    }

    /// Prefer a snapshot, then a kernel copy in cancellable pieces, then the provider's portable copy.
    /// Both fast paths must enforce the same size and source checks as the portable one.
    @discardableResult static func clone(_ source: Int32, to destination: Int32, limit: Int64,
                                         copy: (Int32, Int32) throws -> Int64) throws -> Int64 {
        try Task.checkCancellation()
        var before = stat()
        guard fstat(source, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size >= 0, before.st_size <= limit else { throw Failure("Invalid transfer source or size.") }
        // FICLONE, _IOW(0x94, 9, int): the same on every Linux architecture.
        if ioctl(destination, 0x4004_9409, source) != 0 {
            guard lseek(source, 0, SEEK_SET) == 0 else { throw Failure("Cannot read the transfer source.") }
            if try !kernelCopy(source, destination, bytes: before.st_size) {
                return try copy(source, destination)
            }
        }
        try Task.checkCancellation()
        var after = stat(), written = stat()
        guard fstat(source, &after) == 0, fstat(destination, &written) == 0,
              written.st_size == before.st_size, after.st_size == before.st_size,
              after.st_mtim.tv_sec == before.st_mtim.tv_sec, after.st_mtim.tv_nsec == before.st_mtim.tv_nsec,
              after.st_ctim.tv_sec == before.st_ctim.tv_sec, after.st_ctim.tv_nsec == before.st_ctim.tv_nsec else {
            throw Failure("The source changed or the transfer was incomplete.")
        }
        return Int64(before.st_size)
    }

    /// Glibc's Swift module does not expose copy_file_range without _GNU_SOURCE. Older systems may lack it.
    private static func kernelCopy(_ source: Int32, _ destination: Int32, bytes: Int) throws -> Bool {
        typealias CopyRange = @convention(c) (Int32, UnsafeMutablePointer<Int>?, Int32, UnsafeMutablePointer<Int>?, Int, UInt32) -> Int
        guard let symbol = dlsym(nil, "copy_file_range") else { return false }
        let copy = unsafeBitCast(symbol, to: CopyRange.self)
        var remaining = bytes
        while remaining > 0 {
            try Task.checkCancellation()
            let copied = copy(source, nil, destination, nil, min(remaining, 8 << 20), 0)
            if copied < 0, errno == EINTR { continue }
            // No bytes moved yet: both offsets still suit the portable copy, even across mounts.
            if copied < 0, remaining == bytes, [EXDEV, EOPNOTSUPP, ENOSYS, EINVAL, EPERM].contains(errno) { return false }
            guard copied > 0 else { throw Failure("Could not copy the complete transfer file.") }
            remaining -= copied
        }
        return true
    }

    public struct Failure: LocalizedError {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
#endif
