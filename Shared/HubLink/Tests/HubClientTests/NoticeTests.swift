// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import HubClient
import XCTest

/// Notices from the Hub's admin, as every client announces them.
extension ChatsTests {
    @MainActor func testNoodletChangesReachEachOpenCopyAndRefreshAfterReconnect() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pairing = HubPairing(directory: folder, deviceName: "Player")
        let id = UUID()
        let writer = UUID()
        let origin = pairing.noodletChanges(for: id, excluding: writer)
        let copies = [pairing.noodletChanges(for: id), pairing.noodletChanges(for: id, excluding: UUID())]
        pairing.noodletDataChanged(UUID(), path: "other", personal: true)
        pairing.noodletDataChanged(id, path: "book", personal: false, pageID: writer)
        pairing.refreshOpenNoodlets()
        pairing.leave()
        var own = [HubPairing.NoodletChange]()
        for await change in origin { own.append(change) }
        XCTAssertEqual(own.map(\.path), [nil])
        for copy in copies {
            var seen = [HubPairing.NoodletChange]()
            for await change in copy { seen.append(change) }
            XCTAssertEqual(seen.map(\.pageID), [writer, nil])
            XCTAssertEqual(seen.map(\.path), ["book", nil])
            XCTAssertEqual(seen.map(\.personal), [false, nil])
        }
    }

    private func notice(_ words: String, at date: Date) -> LinkMessage {
        LinkMessage(id: UUID(), conversationID: hub.conversationID, author: .system, body: "From this Hub's admin: " + words,
                    createdAt: date, delivered: true)
    }

    /// The notices announced as `messages` arrive together, as after time away.
    private func announced(_ messages: [LinkMessage]) async throws -> [String] {
        let chats = try await joinedChats()
        var arrived: [String] = []
        chats.onArrival = { arrived.append($0.body) }
        try await chats.reload()
        hub.messages.append(contentsOf: messages)
        try await chats.apply(.conversationChanged(conversationID: hub.conversationID, count: hub.messages.count))
        return arrived
    }

    func testANoticeToEveryoneIsAnnouncedOnceThoughItLandsInEachConversation() async throws {
        // A notice to everyone lands in each conversation as a message of its own, saying the same at the same moment.
        let now = Date()
        let arrived = try await announced([notice("Restarting at noon", at: now), notice("Restarting at noon", at: now.addingTimeInterval(1))])
        XCTAssertEqual(arrived, ["From this Hub's admin: Restarting at noon"])
    }

    func testADifferentNoticeInTheSameBurstIsAnnouncedToo() async throws {
        let now = Date()
        let arrived = try await announced([notice("Restarting at noon", at: now), notice("Back at one", at: now)])
        XCTAssertEqual(arrived, ["From this Hub's admin: Restarting at noon", "From this Hub's admin: Back at one"])
    }

    func testTheSameWordsSentAgainLaterAreAnnouncedAgainEvenWhenTheyArriveTogether() async throws {
        let now = Date()
        let arrived = try await announced([notice("Restarting at noon", at: now.addingTimeInterval(-600)),
                                           notice("Restarting at noon", at: now)])
        XCTAssertEqual(arrived.count, 2)
    }
}
