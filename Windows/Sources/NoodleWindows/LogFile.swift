// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

/// Noodle's log on Windows: what ProductLog writes, kept in Noodle.log in a Logs folder beside this PC's workspace
/// (AppData\Local\Noodle\Logs), which Help › Open Logs Folder shows. A window app's standard error goes nowhere, so
/// without it the log was lost. Past `limit` the file starts again, keeping the `kept` files before it as Noodle.1.log
/// and so on. Lines are as the Mac's unified log shows them: values not marked public read `<private>`.
final class LogFile: @unchecked Sendable {
    let folder: URL
    private let limit: UInt64
    private let kept: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var size: UInt64 = 0

    init(folder: URL, limit: UInt64 = 5_000_000, kept: Int = 2) {
        self.folder = folder
        self.limit = limit
        self.kept = kept
    }

    var file: URL { folder.appendingPathComponent("Noodle.log") }

    /// Where the app's log goes, beside the workspace it runs, so a copy run on its own data keeps its own log too.
    @MainActor static var appFolder: URL { LocalRuntime.defaultRoot.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true) }

    /// Sends every line ProductLog writes to the app's log file, and to standard error, which a build started from a
    /// terminal still shows.
    @MainActor static func start() {
        let log = LogFile(folder: appFolder)
        ProductLog.sink = { entry in
            let line = "[\(entry.subsystem) \(entry.category.rawValue)] \(entry.level.rawValue): "
            log.write(line + entry.shown)
            try? FileHandle.standardError.write(contentsOf: Data((line + entry.line + "\n").utf8))
        }
    }

    /// Adds a line, with the time it was written.
    func write(_ line: String) {
        let data = Data("\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))) \(line)\n".utf8)
        lock.lock()
        defer { lock.unlock() }
        if handle == nil { open() }
        if size > 0, size + UInt64(data.count) > limit {
            roll()
            open()
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += UInt64(data.count)
        } catch {
            try? handle.close()
            self.handle = nil
        }
    }

    /// The file for adding to, carrying on from what an earlier launch wrote.
    private func open() {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if !manager.fileExists(atPath: file.path) { manager.createFile(atPath: file.path, contents: nil) }
        guard let opened = try? FileHandle(forWritingTo: file) else { return }
        size = (try? opened.seekToEnd()) ?? 0
        handle = opened
    }

    /// Noodle.log becomes Noodle.1.log, each kept one moves up a number, and the oldest goes.
    private func roll() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        func numbered(_ index: Int) -> URL { folder.appendingPathComponent("Noodle.\(index).log") }
        try? manager.removeItem(at: numbered(kept))
        for index in stride(from: kept - 1, through: 1, by: -1) where manager.fileExists(atPath: numbered(index).path) {
            try? manager.moveItem(at: numbered(index), to: numbered(index + 1))
        }
        try? manager.moveItem(at: file, to: numbered(1))
        size = 0
    }
}
