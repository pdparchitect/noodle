// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import WinSDK

/// A replacement of spaces.json can be denied for more than a second while Windows holds
/// the previous file. Never wait for that on the UI thread or retry an unrelated write.
struct SpaceWriter: Sendable {
    var write: @Sendable (Data, URL) throws -> Void = { try AtomicFile.write($0, to: $1) }
    var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    @concurrent func save(_ data: Data, to file: URL) async throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Some holds clear around 1.4 seconds, others have outlasted three seconds.
        // Try at 0.25, 0.75, 1.5, 3 and 5 seconds. Permanent denials must surface too.
        var delays = [250, 500, 750, 1500, 2000].makeIterator()
        var original: Data?
        while true {
            do { return try write(data, file) }
            catch {
                let failure = error as NSError
                guard failure.domain == "Windows", failure.code == Int(ERROR_ACCESS_DENIED),
                      let delay = delays.next(), let previous = original ?? contents(of: file) else { throw error }
                original = previous
                try await wait(.milliseconds(delay))
                // Never retry over a file someone else has replaced or removed while we waited.
                guard contents(of: file) == previous else { throw error }
            }
        }
    }

    private func contents(of file: URL) -> Data? {
        let attributes = file.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES,
              attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT) == 0 else { return nil }
        return try? Data(contentsOf: file)
    }
}

/// Queue intentions, not snapshots. Each edit starts from the last successfully published
/// spaces, even when the edit ahead of it suspended for a retry or ultimately failed.
@MainActor final class SpaceEdits {
    let list: SpaceList
    private let writer: SpaceWriter
    private var tail: Task<Void, Never>?

    init(_ list: SpaceList, writer: SpaceWriter = SpaceWriter()) {
        self.list = list
        self.writer = writer
    }

    func edit<Result: Sendable>(_ change: @escaping @MainActor (SpaceList) throws -> Result) async throws -> Result {
        try await submit(change).value
    }

    func submit<Result: Sendable>(_ change: @escaping @MainActor (SpaceList) throws -> Result) -> Task<Result, Error> {
        let task = Task { @MainActor [tail, list, writer] in
            await tail?.value
            return try await list.edit(change) { data, file in
                try await writer.save(data, to: file)
            }
        }
        tail = Task { _ = await task.result }
        return task
    }
}
