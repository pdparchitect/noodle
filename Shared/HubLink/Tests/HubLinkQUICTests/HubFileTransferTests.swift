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
