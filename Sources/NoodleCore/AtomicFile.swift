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
        #if os(Windows)
        try WindowsAtomicFile.write(data, to: destination)
        #else
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".noodle-write-" + UUID().uuidString)
        do {
            try data.write(to: temporary)
            // A file replaced keeps its permissions, as with `.atomic`.
            var status = stat()
            if lstat(destination.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG {
                _ = chmod(temporary.path, status.st_mode & 0o7777)
            }
            guard renameFile(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            // Only then is it still there: once renamed, it is the destination.
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        #endif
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

#if !os(Windows)
private func renameFile(_ source: String, _ destination: String) -> Int32 { rename(source, destination) }
#endif
