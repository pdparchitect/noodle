// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import Testing
@testable import NoodleWindowsApp

@MainActor struct SpaceEditsTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("spaces.json") }
    private let first = CustomSpace.Member(hub: nil, id: UUID())
    private let second = CustomSpace.Member(hub: nil, id: UUID())

    /// The first N attempts encounter the same denial as a failed replacement on Windows.
    final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var writes = 0
        private let failures: Int
        init(_ failures: Int) { self.failures = failures }
        var count: Int { lock.withLock { writes } }

        func write(_ data: Data, _ file: URL) throws {
            let attempt = lock.withLock { writes += 1; return writes }
            if attempt <= failures {
                throw NSError(domain: "Windows", code: 5, userInfo: [NSLocalizedDescriptionKey: "Denied \(attempt)"])
            }
            try AtomicFile.write(data, to: file)
        }
    }

    @Test func synchronousSpaceListsStillPrepareTheirFolderAndPublishOnlyAfterSaving() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try SpaceList(file: file, save: AtomicFile.write).add(named: "Studio")
        let list = SpaceList(file: file) { _, _ in throw CocoaError(.fileWriteNoPermission) }
        #expect(throws: CocoaError.self) { try list.rename(original.id, to: "Renamed") }
        #expect(list.spaces == [original])
        #expect(SpaceList(file: file).spaces == [original])
    }

    @Test func aPendingRetryLeavesTheWindowFreeAndPublishesInOrder() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = SpaceList(file: file, save: AtomicFile.write)
        try list.setPinned(true, first, in: CustomSpace.allID)
        let attempts = Attempts(3)
        let (paused, entered) = AsyncStream<Duration>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let writer = SpaceWriter(write: { try attempts.write($0, $1) }, wait: { duration in
            entered.yield(duration)
            for await _ in resume { break }
        })
        let edits = SpaceEdits(list, writer: writer)
        let add = edits.submit { try $0.setPinned(true, second, in: CustomSpace.allID) }
        Task { _ = await add.result; entered.finish() }
        let remove = edits.submit { try $0.setPinned(false, first, in: CustomSpace.allID) }
        var delays = paused.makeAsyncIterator()
        for (index, ms) in [250, 500, 750].enumerated() {
            let delay = await delays.next()
            #expect(delay == .milliseconds(ms))
            // Back on the main actor while saving is paused. Neither edit has been published.
            #expect(attempts.count == index + 1)
            #expect(list.space(CustomSpace.allID)?.pins == [first])
            #expect(SpaceList(file: file).space(CustomSpace.allID)?.pins == [first])
            release.yield()
        }
        release.finish()
        try await add.value
        try await remove.value
        #expect(attempts.count == 5)
        #expect(list.space(CustomSpace.allID)?.pins == [second])
        #expect(SpaceList(file: file).space(CustomSpace.allID)?.pins == [second])
    }

    @Test func finalDenialPreservesPinsAndDoesNotBlockTheNextEdit() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = SpaceList(file: file, save: AtomicFile.write)
        try list.setPinned(true, first, in: CustomSpace.allID)
        let before = try Data(contentsOf: file)
        let attempts = Attempts(6)
        let edits = SpaceEdits(list, writer: SpaceWriter(write: { try attempts.write($0, $1) }, wait: { _ in }))
        do {
            try await edits.edit { try $0.setPinned(false, first, in: CustomSpace.allID) }
            Issue.record("Expected the final denial")
        } catch {
            #expect((error as NSError).domain == "Windows")
            #expect((error as NSError).code == 5)
            #expect(error.localizedDescription == "Denied 6")
        }
        #expect(try Data(contentsOf: file) == before)
        #expect(list.space(CustomSpace.allID)?.pins == [first])
        try await edits.edit { try $0.setPinned(true, second, in: CustomSpace.allID) }
        #expect(SpaceList(file: file).space(CustomSpace.allID)?.pins == [first, second])
    }

    @Test func aChangedFileIsNeverReplacedByAnOldRetry() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = SpaceList(file: file, save: AtomicFile.write)
        try list.setPinned(true, first, in: CustomSpace.allID)
        let attempts = Attempts(1)
        let newer = Data("later".utf8), destination = file
        let writer = SpaceWriter(write: { try attempts.write($0, $1) }, wait: { _ in
            try newer.write(to: destination)
        })
        let edits = SpaceEdits(list, writer: writer)
        await #expect(throws: NSError.self) { try await edits.edit { try $0.setPinned(true, second, in: CustomSpace.allID) } }
        #expect(attempts.count == 1)
        #expect(try Data(contentsOf: file) == newer)
    }

    @Test func noRetryForAnotherErrorOrAnInvalidDestination() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (target, code) in [(file, 5), (folder, 5), (file, 32)] {
            if code == 32 { try Data().write(to: file) }
            let writer = SpaceWriter(write: { _, _ in throw NSError(domain: "Windows", code: code) },
                                     wait: { _ in Issue.record("Unexpected retry") })
            await #expect(throws: NSError.self) { try await writer.save(Data(), to: target) }
        }
    }
}
