// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation

/// A Linux computer's writable disk, an ext4 image its overlay writes to, grown on this machine while the computer is
/// stopped: the image gets larger, e2fsck checks its file system as resize2fs requires, and resize2fs grows it to fill
/// the image. It never shrinks.
enum ContainerDisks {
    static func grow(_ disk: URL, to bytes: UInt64) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: disk.path)[.size] as? NSNumber)?.uint64Value ?? 0
        guard bytes >= size else { throw ComputerError("A computer’s disk capacity cannot shrink.") }
        guard bytes > size else { return }
        let handle = try FileHandle(forWritingTo: disk)
        try handle.truncate(atOffset: bytes)
        try handle.close()
        // e2fsck answers 1 when it fixed something, which is still a file system resize2fs takes.
        try run("e2fsck", ["-f", "-y", disk.path], accepting: [0, 1])
        try run("resize2fs", [disk.path], accepting: [0])
    }

    private static func run(_ tool: String, _ arguments: [String], accepting codes: Set<Int32>) throws {
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [tool] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do { try process.run() } catch { throw ComputerError("Growing a Linux computer’s disk needs e2fsprogs (\(tool)) on this machine.") }
        process.waitUntilExit()
        guard codes.contains(process.terminationStatus) else {
            if process.terminationStatus == 127 { throw ComputerError("Growing a Linux computer’s disk needs e2fsprogs (\(tool)) on this machine.") }
            let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ComputerError("The disk could not grow: \(tool) said \(said.isEmpty ? "nothing" : said)")
        }
    }
}
