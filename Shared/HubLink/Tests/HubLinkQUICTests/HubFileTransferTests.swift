// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import XCTest

@MainActor final class HubFileTransferTests: XCTestCase {
    private enum FixtureError: Error { case repeatedOffset }

    private func file() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testOverlappingPreviewsReturnTheBytesForEachConversation() async throws {
        let root = file()
        let pairing = HubPairing(directory: root, deviceName: "Test")
        let first = UUID(), second = UUID(), attachment = UUID()
        var requests: [UUID: Int] = [:]
        func start(_ conversation: UUID) -> Task<URL?, Error> {
            let destination = root.appendingPathComponent(conversation.uuidString).appendingPathComponent("thumbnail")
            return pairing.previewTask(of: attachment, in: conversation, pixels: 720, savingTo: destination) { query in
                guard case .attachmentPreview(let room, let id, let pixels) = query,
                      id == attachment, pixels == 720 else { throw FixtureError.repeatedOffset }
                requests[room, default: 0] += 1
                return .picture(Data(room.uuidString.utf8))
            }
        }

        // All three registrations run on the main actor before any transfer can finish.
        let one = start(first), duplicate = start(first), two = start(second)
        for (room, task) in [(first, one), (first, duplicate), (second, two)] {
            let result = try await task.value
            let url = try XCTUnwrap(result)
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, room.uuidString)
            XCTAssertEqual(try Data(contentsOf: url), Data(room.uuidString.utf8))
        }
        XCTAssertEqual(requests, [first: 1, second: 1])
    }

    func testOverlappingOriginalDownloadsKeepBothConversationsFilesAndAllowRetry() async throws {
        let root = file()
        let pairing = HubPairing(directory: root, deviceName: "Test")
        let attachment = LinkAttachment(id: UUID(), filename: "report.txt", mediaType: "text/plain", byteCount: 36)
        let first = UUID(), second = UUID()
        var requests: [UUID: Int] = [:]
        func start(_ room: UUID, fail: Bool = false) -> Task<URL, Error> {
            let url = root.appendingPathComponent(room.uuidString).appendingPathComponent(attachment.filename)
            return pairing.cachedFileTask(attachment, from: room, savingTo: url) { _, source, staging in
                requests[source, default: 0] += 1
                try Data(source.uuidString.utf8).write(to: staging)
                if fail { throw FixtureError.repeatedOffset }
            }
        }
        do {
            _ = try await start(first, fail: true).value
            XCTFail("Expected the interrupted download to fail")
        } catch FixtureError.repeatedOffset {}
        let incomplete = root.appendingPathComponent(first.uuidString).appendingPathComponent(attachment.filename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: incomplete.path))
        let one = start(first), duplicate = start(first), two = start(second)
        for (room, download) in [(first, one), (first, duplicate), (second, two)] {
            let result = try await download.value
            XCTAssertEqual(result.deletingLastPathComponent().lastPathComponent, room.uuidString)
            XCTAssertEqual(try Data(contentsOf: result), Data(room.uuidString.utf8))
        }
        XCTAssertEqual(requests, [first: 2, second: 1])
    }

    func testCacheTrimmingCountsProtectedBytesAndOnlyDropsWhatIsNeeded() throws {
        let root = file()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = try [("queued", true), ("first", false), ("second", false)].enumerated().map { index, item in
            let url = root.appendingPathComponent(item.0)
            try Data([1, 2]).write(to: url)
            return (url: url, size: Int64(2), used: Date(timeIntervalSince1970: Double(index)), keep: item.1)
        }
        XCTAssertTrue(HubPairing.trimCachedFiles(files, over: 6).isEmpty)
        XCTAssertEqual(HubPairing.trimCachedFiles(files, over: 4), [files[1].url])
        XCTAssertEqual(HubPairing.trimCachedFiles([files[0], files[2]], over: 1), [files[2].url])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["queued"])
    }

    func testMissingAndFailedPreviewsCanBeRequestedAgain() async throws {
        let root = file(), url = root.appendingPathComponent("thumbnail")
        let pairing = HubPairing(directory: root, deviceName: "Test")
        let conversation = UUID(), attachment = UUID()
        func ask(_ reply: LinkResponse) async throws -> URL? {
            try await pairing.previewTask(of: attachment, in: conversation, pixels: 720, savingTo: url) { _ in reply }.value
        }
        let absent = try await ask(.picture(nil))
        XCTAssertNil(absent)
        do {
            _ = try await ask(.done)
            XCTFail("An unexpected reply was accepted as a preview")
        } catch is LinkError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let result = try await ask(.picture(Data([3, 4])))
        XCTAssertEqual(result, url)
        XCTAssertEqual(try Data(contentsOf: url), Data([3, 4]))
    }

    func testUploadStopsWhenTheSourceShrinksDuringTheTransfer() async throws {
        let url = file()
        let size = LinkProtocol.chunkSize + 2
        try Data(repeating: 1, count: size).write(to: url)
        var offsets: [Int] = []
        do {
            try await HubPairing.upload(url, byteCount: size) { offset, data in
                offsets.append(offset)
                // Bound the old loop without a timeout. The Hub acknowledges each piece it receives.
                if offsets.count > 2 { throw FixtureError.repeatedOffset }
                if offset == 0 {
                    let writer = try FileHandle(forWritingTo: url)
                    defer { try? writer.close() }
                    try writer.truncate(atOffset: UInt64(data.count))
                }
                return .done
            }
            XCTFail("The file ended before its declared length")
        } catch {
            XCTAssertTrue(error is LinkError, "Upload failed only after the fixture stopped it: \(error)")
        }
        XCTAssertEqual(offsets, [0])
    }

    func testUploadSaysHowMuchArrivedAndStopsBetweenPieces() async throws {
        let url = file(), size = 2 * LinkProtocol.chunkSize + 1
        try Data(repeating: 1, count: size).write(to: url)
        let heard = Progress()
        try await HubPairing.upload(url, byteCount: size, progress: { heard.bytes.append($0) }) { _, _ in .done }
        let all = await heard.bytes
        XCTAssertEqual(all, [LinkProtocol.chunkSize, 2 * LinkProtocol.chunkSize, size])

        let stopped = Progress()
        let upload = Task {
            try await HubPairing.upload(url, byteCount: size, progress: { stopped.bytes.append($0) }) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .done
            }
        }
        do {
            try await upload.value
            XCTFail("A cancelled upload went on")
        } catch is CancellationError {}
        let first = await stopped.bytes
        XCTAssertEqual(first, [LinkProtocol.chunkSize], "The piece on its way still counts")
    }

    @MainActor private final class Progress { nonisolated init() {}; var bytes: [Int] = [] }

    func testUploadRejectsBytesBeyondTheDeclaredLengthAndUnexpectedAcknowledgements() async throws {
        let url = file()
        try Data([1, 2]).write(to: url)
        var sent = 0
        do {
            try await HubPairing.upload(url, byteCount: 1) { _, _ in sent += 1; return .done }
            XCTFail("Upload sent more bytes than declared")
        } catch is LinkError {}
        XCTAssertEqual(sent, 0)
        do {
            try await HubPairing.upload(url, byteCount: 2) { _, _ in .picture(nil) }
            XCTFail("Upload reported success without an acknowledgement")
        } catch is LinkError {}
    }

    func testClosingThePreviewDiscardsTheInFlightChunkAndStopsRequestingMore() async throws {
        let destination = file()
        var offsets: [Int] = []
        let download = Task {
            try await HubPairing.download(to: destination, byteCount: 2) { offset in
                offsets.append(offset)
                if offset == 0 { withUnsafeCurrentTask { $0?.cancel() } }
                return .chunk(data: Data([1]), total: 2)
            }
        }
        do {
            try await download.value
            XCTFail("A cancelled preview finished downloading")
        } catch is CancellationError {}
        XCTAssertEqual(offsets, [0])
        XCTAssertEqual(try Data(contentsOf: destination), Data())
    }

    func testCancelledPreviewLeavesNoPartialFileAndRetryReportsBytesFromZero() async throws {
        let destination = file()
        var received: [Int] = []
        var staging: URL?
        func attempt(cancel: Bool) async throws -> URL {
            try await HubPairing.stageFile(at: destination) { temporary in
                staging = temporary
                try await HubPairing.download(to: temporary, byteCount: 2, progress: { bytes in
                    received.append(bytes)
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                }) { offset in .chunk(data: Data([UInt8(offset)]), total: 2) }
            }
        }
        do {
            _ = try await Task { try await attempt(cancel: true) }.value
            XCTFail("A partial download was published")
        } catch is CancellationError {}
        XCTAssertEqual(received, [1])
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(staging).path))
        let result = try await attempt(cancel: false)
        XCTAssertEqual(received, [1, 1, 2])
        XCTAssertEqual(try Data(contentsOf: result), Data([0, 1]))
    }

    func testDownloadRejectsIncompleteAndInconsistentRepliesAndCanRetry() async throws {
        let url = file()
        let first = LinkResponse.chunk(data: Data([1]), total: 3)
        let cases: [(String, Int?, [LinkResponse])] = [
            ("premature end of file", 3, [first, .chunk(data: Data(), total: 3)]),
            ("more bytes than advertised", 1, [.chunk(data: Data([1, 2]), total: 1)]),
            ("attachment size differs from its listing", 3, [.chunk(data: Data([1]), total: 1)]),
            ("background size changes between pieces", nil, [first, .chunk(data: Data([2]), total: 2)]),
            ("invalid background size", nil, [.chunk(data: Data(), total: -1)]),
            ("response without file data", nil, [.done])
        ]
        for (reason, size, replies) in cases {
            var pieces = replies.makeIterator()
            do {
                try await HubPairing.download(to: url, byteCount: size) { _ in
                    guard let response = pieces.next() else { throw FixtureError.repeatedOffset }
                    return response
                }
                XCTFail("Download reported success: \(reason)")
            } catch is LinkError {}
        }
        try await HubPairing.download(to: url, byteCount: 3) { offset in
            offset == 0 ? first : .chunk(data: Data([2, 3]), total: 3)
        }
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2, 3]))
    }

    func testEmptyAndMultiPieceFilesRoundTripAtTheCorrectOffsets() async throws {
        let source = file(), destination = file()
        for bytes in [Data(), Data(repeating: 5, count: LinkProtocol.chunkSize) + Data([9])] {
            try bytes.write(to: source)
            var chunks: [Int: Data] = [:]
            var offsets: [Int] = []
            try await HubPairing.upload(source, byteCount: bytes.count) { offset, data in
                offsets.append(offset)
                chunks[offset] = data
                return .done
            }
            XCTAssertEqual(offsets, bytes.isEmpty ? [0] : [0, LinkProtocol.chunkSize])
            var requests: [Int] = []
            try await HubPairing.download(to: destination, byteCount: bytes.count) { offset in
                requests.append(offset)
                guard let data = chunks[offset] else { throw FixtureError.repeatedOffset }
                return .chunk(data: data, total: bytes.count)
            }
            XCTAssertEqual(requests, offsets)
            XCTAssertEqual(try Data(contentsOf: destination), bytes)
        }
    }
}
