import Foundation
import HubLink
@testable import HubClient
import XCTest

/// Notices from the Hub's admin, as every client announces them.
extension ChatsTests {
    func testANoticeToEveryoneIsAnnouncedOnceThoughItLandsInEachConversation() async throws {
        let chats = try await joinedChats()
        var arrived: [String] = []
        chats.onArrival = { arrived.append($0.body) }
        try await chats.reload()

        // A notice to everyone lands in each conversation as a message of its own, saying the same.
        for _ in 0..<2 {
            hub.messages.append(LinkMessage(id: UUID(), conversationID: hub.conversationID, author: .system,
                                            body: "From this Hub's admin: Restarting at noon", createdAt: Date(), delivered: true))
            try await chats.apply(.conversationChanged(conversationID: hub.conversationID, count: hub.messages.count))
        }

        XCTAssertEqual(arrived, ["From this Hub's admin: Restarting at noon"])
    }
}
