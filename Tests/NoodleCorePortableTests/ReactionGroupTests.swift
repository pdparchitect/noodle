import Foundation
@testable import NoodleCore
import XCTest

/// A message's reactions grouped as the Mac's badges and Windows' chips show them, worked out once in NoodleCore.
final class ReactionGroupTests: XCTestCase {
    func testEachEmojiOnceInTheOrderFirstChosen() {
        let bot = MessageAuthor.agent(UUID())
        func reaction(_ emoji: String, by author: MessageAuthor) -> MessageReaction {
            MessageReaction(id: UUID(), author: author, emoji: emoji, createdAt: Date())
        }
        var message = ChatMessage(conversationID: UUID(), author: bot, body: "Shipped", delivery: .delivered)
        message.reactions = [reaction("🎉", by: bot), reaction("👍", by: .user), reaction("🎉", by: .user)]
        let groups = message.reactionGroups
        XCTAssertEqual(groups.map(\.emoji), ["🎉", "👍"])
        XCTAssertEqual(groups.map { $0.reactions.count }, [2, 1])
        XCTAssertTrue(groups.allSatisfy(\.isMine))
        XCTAssertFalse(ReactionGroup(emoji: "🎉", reactions: [reaction("🎉", by: bot)]).isMine)
        XCTAssertTrue(ChatMessage(conversationID: UUID(), author: bot, body: "", delivery: .delivered).reactionGroups.isEmpty)
    }
}
