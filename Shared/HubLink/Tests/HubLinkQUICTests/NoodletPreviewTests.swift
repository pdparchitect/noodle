// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

final class NoodletPreviewTests: XCTestCase {
    func testAPreviewIsFetchedInPiecesOnceUntilItChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoodletPreviewTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID(), pieces = [0: Data("vid".utf8), 3: Data("eo".utf8)]
        var asked: [Int] = []
        func file(_ revision: String) async throws -> URL? {
            try await NoodletPreview.file(id, revision: revision, kind: "mp4", in: folder) { offset in
                asked.append(offset)
                return pieces[offset].map { ($0, offset == 3) }
            }
        }
        let copy = try await file("1"), first = try XCTUnwrap(copy)
        XCTAssertEqual(try Data(contentsOf: first), Data("video".utf8))
        XCTAssertEqual(first.pathExtension, "mp4")
        _ = try await file("1")
        XCTAssertEqual(asked, [0, 3], "Kept, so not asked for again")

        let picture = try await NoodletPreview.file(id, revision: "1", kind: "png", in: folder) { _ in (Data("png".utf8), true) }
        let newer = try await file("2")
        XCTAssertNotEqual(newer, first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path), "The old one goes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(picture).path), "The picture is not a video")

        let none = try await NoodletPreview.file(UUID(), revision: "1", kind: "mp4", in: folder) { _ in nil }
        XCTAssertNil(none)
    }

    @MainActor func testCardCacheChecksAccessBeforeReuseAndStopsWhenCancelled() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID(), video = Data("video".utf8)
        var asked = [Int]()
        var allowed = true
        func file() async throws -> URL? {
            try await NoodletPreview.cardFile(id, revision: "1", in: folder) { offset in
                asked.append(offset)
                guard allowed else { return nil }
                return (video.dropFirst(offset).prefix(3), video.count)
            }
        }
        let first = try await file()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(first)), video)
        let cached = try await file()
        XCTAssertEqual(cached, first)
        XCTAssertEqual(asked, [0, 3, 4])
        allowed = false
        let revoked = try await file()
        XCTAssertNil(revoked)
        let cancelled = Task { try await NoodletPreview.cardFile(id, revision: "2", in: folder) { offset in
            withUnsafeCurrentTask { $0?.cancel() }
            return (video, video.count)
        } }
        let result = try? await cancelled.value
        XCTAssertNil(result)
    }
}
