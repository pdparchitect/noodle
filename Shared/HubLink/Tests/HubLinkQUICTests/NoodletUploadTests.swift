// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import HubWire
import XCTest

final class NoodletUploadTests: XCTestCase {
    @MainActor func testRestartAfterInterruptedPiece() async throws {
        let n = LinkProtocol.chunkSize
        let data = Data(repeating: 7, count: 2 * n + 4).dropFirst(3)
        var sent = [LinkNoodletUpload]()
        var progress = [Double]()
        func attempt() async throws {
            try await LinkNoodletUpload.send(data, request: { request in
                guard case .shareNoodlet(let piece) = request else { throw LinkError("Wrong request") }
                sent.append(piece)
                if sent.count == 2 { throw LinkError("Disconnected") }
                return .done
            }, progress: { progress.append($0) })
        }
        do { try await attempt(); XCTFail("Expected interruption") }
        catch { XCTAssertEqual(error as? LinkError, LinkError("Disconnected")) }
        let step = Double(n) / Double(data.count)
        XCTAssertEqual(progress, [step])
        try await attempt()
        XCTAssertEqual(progress, [step, step, 2 * step, 1])
        XCTAssertEqual(sent.map(\.offset), [0, n, 0, n, 2 * n])
        XCTAssertEqual(Set(sent.map(\.id)).count, 2)
        XCTAssertNotEqual(sent.first?.id, sent.last?.id)
        XCTAssertTrue(sent.allSatisfy { $0.total == data.count && $0.data.count <= n })
        XCTAssertEqual(sent.suffix(3).reduce(Data()) { $0 + $1.data }, data)
    }

    @MainActor func testCancellationStopsBeforeSendingAnotherPiece() async throws {
        let task = Task { @MainActor in
            var requests = 0
            do {
                try await LinkNoodletUpload.send(Data(repeating: 1, count: LinkProtocol.chunkSize + 1), request: { _ in
                    requests += 1
                    return .done
                }, progress: { _ in withUnsafeCurrentTask { $0?.cancel() } })
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
            return requests
        }
        let count = try await task.value
        XCTAssertEqual(count, 1)
    }

    @MainActor func testUnexpectedReplyNeverAdvancesProgress() async {
        do {
            try await LinkNoodletUpload.send(Data([3]), request: { _ in .people([]) }, progress: { _ in XCTFail() })
            XCTFail("Expected a rejected reply")
        } catch { XCTAssertTrue(error is LinkError) }
    }
}
