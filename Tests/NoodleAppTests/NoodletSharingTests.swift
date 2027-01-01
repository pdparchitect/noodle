// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletRuntime
import XCTest
@testable import Noodle

@MainActor final class NoodletSharingTests: XCTestCase {
    private func source(markedPrivate: Bool = false,
                        read: @escaping @Sendable (NoodletStoreCall) async throws -> NoodletValue) throws -> NoodletTransfer {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var manifest = NoodletManifest(title: "Book List")
        manifest.isPrivate = markedPrivate
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("noodlet.json"))
        try Data("Books".utf8).write(to: root.appendingPathComponent("index.html"))
        let paths = ["index.html", "noodlet.json"]
        let index = NoodletIndex(files: try paths.map { try NoodletIndex.file($0, in: root) })
        let archive = root.appendingPathComponent("archive")
        try NoodletArchive.write(paths, from: root, to: archive)
        let bytes = try Data(contentsOf: archive)
        return NoodletTransfer(id: UUID(), revision: index.revision, byteCount: index.files.reduce(0) { $0 + $1.byteCount },
                               archive: { offset in (Data(bytes.dropFirst(offset)), bytes.count) }, read: read)
    }

    func testOptInCopiesOnlySharedFiles() async throws {
        let person = UUID()
        let original = try source { call in
            switch call.operation {
            case "list": return .entries([.init(path: "shelf/books", size: 1, modified: "")])
            case "read" where call.path == "shelf/books": return .text("QQ==")
            default: throw LinkError("Unexpected access to a personal file or a secret")
            }
        }
        let data = try await original.encoded(people: [person], includeData: true)
        let copy = try JSONDecoder().decode(LinkNoodletShare.self, from: data)
        XCTAssertEqual(copy.sourceID, original.id)
        XCTAssertEqual(copy.people, [person])
        XCTAssertEqual(Set(copy.files.keys), ["noodlet.json", "index.html"])
        XCTAssertEqual(copy.sharedData, ["shelf/books": Data([65])])
    }

    func testAnEmptyStartDoesNotReadTheStore() async throws {
        let original = try source { _ in throw LinkError("Unexpected read") }
        let data = try await original.encoded(people: nil, includeData: false)
        let copy = try JSONDecoder().decode(LinkNoodletShare.self, from: data)
        XCTAssertNil(copy.sharedData)
        XCTAssertNil(copy.people)
    }

    func testUpdateCannotRecreateAWithdrawnCopyOrCarryASeed() async throws {
        let original = try source { _ in throw LinkError("Updates must not read the source store") }
        for oldAudience: [UUID]? in [nil, [UUID()]] {
            let data = try await original.encoded(people: oldAudience, includeData: true, updating: true)
            let update = try JSONDecoder().decode(LinkNoodletShare.self, from: data)
            XCTAssertEqual(update.people, [], "An empty audience is rejected if the update becomes a creation")
            XCTAssertNil(update.sharedData)
        }
    }

    func testRejectsPrivateSnapshotBeforeReadingData() async throws {
        let original = try source(markedPrivate: true) { _ in throw LinkError("Unexpected read") }
        do {
            _ = try await original.encoded(people: nil, includeData: true)
            XCTFail("Shared a private package")
        } catch { XCTAssertEqual(error as? LinkError, NoodletTransfer.isPrivate) }
    }

    func testOversizeSeedStopsBeforeTheRead() async throws {
        let original = try source { call in
            if call.operation == "list" { return .entries([.init(path: "books", size: 7, modified: "")]) }
            throw LinkError("Unexpected read")
        }
        do {
            _ = try await original.sharedData(remaining: 6, count: 1)
            XCTFail("Accepted an oversized seed")
        } catch { XCTAssertEqual(error as? LinkError, NoodletTransfer.tooLarge) }
    }

    func testOldAndDisabledHubsGiveDifferentAdvice() {
        XCTAssertTrue(NoodletDestination.refusal(nil)?.contains("Update") == true)
        XCTAssertTrue(NoodletDestination.refusal(false)?.contains("Allow Noodlet Sharing") == true)
        XCTAssertNil(NoodletDestination.refusal(true))
    }
}
