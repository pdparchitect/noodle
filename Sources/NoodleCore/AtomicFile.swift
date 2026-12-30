// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
import WindowsPOSIX
#endif
import Foundation

/// Publish complete data using a temporary file in the destination directory.
/// Foundation's replacement-directory API can require writes outside a
/// restricted workspace, and may expose an empty newly created destination.
/// Use it instead of `Data.write(to:options: .atomic)` in code Windows runs: there, until swift-foundation
/// 003ff73dd5 (#2446) is in the toolchain, `.atomic` opens its temporary file so that every program started
/// meanwhile inherits it, without letting it be renamed, and the write fails with Windows error 32 until
/// that program ends. The plain write below opens its file for this process alone, and `rename` replaces
/// the destination even while someone reads it, where MoveFileEx refuses.
public enum AtomicFile {
    public static func write(_ data: Data, to destination: URL) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".noodle-write-" + UUID().uuidString)
        do {
            try data.write(to: temporary)
            #if os(Windows)
            // Windows' own code, which errno blurs: 5 and 32 are both EACCES. Read at once, before anything resets it.
            func rename() -> DWORD? {
                temporary.path.withCString { from in
                    destination.path.withCString { to in noodle_renameat(AT_FDCWD, from, AT_FDCWD, to) == 0 ? nil : GetLastError() }
                }
            }
            // Something that opens a new file for a moment, such as an antivirus scanning it, can refuse the rename
            // with a sharing violation (32), so try again every 20 ms for up to 300 ms. A program that inherited the
            // file would hold it until it ended, far longer; access denied (5) fails at once.
            var failure = rename()
            let start = GetTickCount64()
            while failure == DWORD(ERROR_SHARING_VIOLATION), GetTickCount64() - start < 300 {
                Sleep(20)
                failure = rename()
            }
            if let failure { throw saveFailure(failure, destination) }
            #else
            // A file replaced keeps its permissions, as with `.atomic`.
            var status = stat()
            if lstat(destination.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG {
                _ = chmod(temporary.path, status.st_mode & 0o7777)
            }
            guard renameFile(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            #endif
        } catch {
            // Only then is it still there: once renamed, it is the destination.
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// Adds the elements of an array to the one a file holds, both as a pretty printing `JSONEncoder` writes them, and gives
    /// the bytes writing all of it would. The file is replaced by a clone that shares its blocks, so only its end is
    /// written, and readers see the old file or the new one. False, with the file as it was, where that cannot be done:
    /// there is no such file, it was written another way, or the volume has no clones.
    static func append(array: Data, to destination: URL) throws -> Bool {
        #if canImport(Darwin)
        let end = Data("\n  }\n]".utf8)
        guard array.starts(with: Data("[\n  {".utf8)), array.suffix(end.count) == end else { return false }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".noodle-write-" + UUID().uuidString)
        guard clonefile(destination.path, temporary.path, UInt32(CLONE_NOFOLLOW)) == 0 else { return false }
        defer { unlink(temporary.path) }
        // A locked file's clone is locked too, and could be neither written nor removed. The file itself stays locked, and
        // refuses to be replaced below.
        guard chflags(temporary.path, 0) == 0 else { return false }
        let file = try FileHandle(forUpdating: temporary)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size > end.count else { return false }
        try file.seek(toOffset: size - UInt64(end.count))
        guard try file.readToEnd() == end else { return false }
        // Over the closing “\n]”, which the new elements bring again.
        try file.seek(toOffset: size - 2)
        try file.write(contentsOf: Data(",".utf8) + array.dropFirst())
        guard renameFile(temporary.path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return true
        #else
        return false
        #endif
    }
}

#if os(Windows)
/// Windows' code, kept, with its own words for it, such as “Couldn’t save “bot.json”: Access is denied.”
private func saveFailure(_ code: DWORD, _ destination: URL) -> NSError {
    var reason = "Windows error \(code)."
    var text: LPWSTR?
    let length = withUnsafeMutablePointer(to: &text) { place in
        FormatMessageW(DWORD(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS),
                       nil, code, 0, UnsafeMutableRawPointer(place).assumingMemoryBound(to: WCHAR.self), 0, nil)
    }
    if let text {
        if length > 0 {
            let words = String(decoding: UnsafeBufferPointer(start: text, count: Int(length)), as: UTF16.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { reason = words }
        }
        LocalFree(text)
    }
    return NSError(domain: "Windows", code: Int(code), userInfo: [
        NSFilePathErrorKey: destination.path,
        NSLocalizedDescriptionKey: "Couldn’t save “\(destination.lastPathComponent)”: \(reason)",
    ])
}
#else
private func renameFile(_ source: String, _ destination: String) -> Int32 { rename(source, destination) }
#endif
