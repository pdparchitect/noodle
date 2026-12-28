// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Unpacked system disks, one per image version and size. A computer's system disk is only ever read, so every
/// computer made from the same image gets a copy of one unpacked disk instead of unpacking the image again. Where the
/// file system clones files (btrfs, APFS) the copy takes a moment and no space.
public struct SystemDisks: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// Puts the system disk of image `digest` at `destination`, unpacking it with `unpack` only when no computer
    /// before needed that version at that size. Two made at once may both unpack it; either copy serves.
    public func place(digest: String, diskGiB: Int, at destination: URL,
                      unpack: (URL) async throws -> Void) async throws {
        let shared = folder.appendingPathComponent("\(Self.name(of: digest))-\(diskGiB)G.ext4")
        if !FileManager.default.fileExists(atPath: shared.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let partial = folder.appendingPathComponent(".\(UUID().uuidString).partial")
            do {
                try await unpack(partial)
                guard rename(partial.path, shared.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
        }
        try Self.copy(shared, to: destination)
    }

    /// Forgets the disks of image versions not in `current`, and unpacks that never finished. Computers keep their
    /// own copies.
    public func prune(keeping current: Set<String>) {
        let kept = Set(current.map(Self.name(of:)))
        let stale = Date().addingTimeInterval(-24 * 3600)
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let name = file.lastPathComponent
            if name.hasSuffix(".partial") {
                // One still being unpacked by another computer's making is left alone.
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if modified < stale { try? FileManager.default.removeItem(at: file) }
            } else if let dash = name.lastIndex(of: "-"), !kept.contains(String(name[..<dash])) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func name(of digest: String) -> String { digest.replacingOccurrences(of: ":", with: "-") }

    /// A clone where the file system makes one, else a whole copy.
    static func copy(_ source: URL, to destination: URL) throws {
        #if os(Linux)
        let from = open(source.path, O_RDONLY | O_CLOEXEC)
        if from >= 0 {
            defer { close(from) }
            let to = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            if to >= 0 {
                // FICLONE, _IOW(0x94, 9, int): the same on every Linux architecture.
                let cloned = ioctl(to, 0x4004_9409, from) == 0
                close(to)
                if cloned { return }
                unlink(destination.path)
            }
        }
        #endif
        // Darwin clones on APFS here.
        try FileManager.default.copyItem(at: source, to: destination)
    }
}
