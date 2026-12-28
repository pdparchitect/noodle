// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Deletions that must not be lost when they fail, such as a removed account's saved secret.
/// Each is written down before it is tried and stays until it succeeds, so the next `run`,
/// even after a restart, tries it again. Deleting something already gone must count as success.
@MainActor public final class DeletionJournal<ID: Codable & Hashable & Sendable> {
    private let url: URL
    public var scheduled: [ID] { (try? read()) ?? [] }
    private var running: Set<ID> = []

    public init(url: URL) {
        self.url = url
    }

    private func read() throws -> [ID] {
        do { return try JSONDecoder().decode([ID].self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
    }

    /// Throws when the deletions could not be written down, so the caller keeps what it would delete.
    public func schedule(_ ids: some Sequence<ID>) throws {
        var next = try read()
        for id in ids where !next.contains(id) { next.append(id) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(JSONEncoder().encode(next), to: url)
    }

    /// Tries every scheduled deletion not already under way, and returns the first failure.
    @discardableResult public func run(_ delete: (ID) async throws -> Void) async -> Error? {
        var failure: Error?
        let pending: [ID]
        do { pending = try read() } catch { return error }
        for id in pending where running.insert(id).inserted {
            defer { running.remove(id) }
            do {
                try await delete(id)
                // A second host can schedule other removals while this deletion is suspended.
                var remaining = try read()
                if let index = remaining.firstIndex(of: id) {
                    remaining.remove(at: index)
                    try AtomicFile.write(JSONEncoder().encode(remaining), to: url)
                }
            } catch { failure = failure ?? error }
        }
        return failure
    }
}
