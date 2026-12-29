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
    public static func answer<Response>(file: Int32, payload: URL, toProvider: Bool, copy: (Int32, Int32) throws -> Int64,
                                        answered: (Response) -> Bool,
                                        _ answer: () async -> Response) async throws -> (Response, Int64?) {
        defer { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
        if toProvider {
            let staged = Glibc.open(payload.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard staged >= 0 else { throw Failure("Cannot stage the file.") }
            defer { close(staged) }
            try clone(file, to: staged, copy: copy)
            return (await answer(), nil)
        }
        let response = await answer()
        guard answered(response) else { return (response, nil) }
        let staged = Glibc.open(payload.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard staged >= 0 else { throw Failure("The file to send back is missing.") }
        defer { close(staged) }
        return (response, try clone(staged, to: file, copy: copy))
    }

    /// A clone where the file system makes one, as btrfs and XFS do within themselves, else a whole copy.
    @discardableResult static func clone(_ source: Int32, to destination: Int32, copy: (Int32, Int32) throws -> Int64) throws -> Int64 {
        var info = stat()
        // FICLONE, _IOW(0x94, 9, int): the same on every Linux architecture.
        if fstat(source, &info) == 0, ioctl(destination, 0x4004_9409, source) == 0 { return Int64(info.st_size) }
        _ = lseek(source, 0, SEEK_SET)
        return try copy(source, destination)
    }

    public struct Failure: LocalizedError {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
#endif
