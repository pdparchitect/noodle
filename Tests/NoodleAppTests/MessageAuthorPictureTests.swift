// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import XCTest
@testable import Noodle

final class MessageAuthorPictureTests: XCTestCase {
    /// A deleted bot's messages stay in its groups with only its ID, and drew no picture at all beside them.
    func testADeletedBotsMessagesShowAStandIn() {
        let kept = AgentRecord(displayName: "Scout")
        let deleted = UUID()

        XCTAssertEqual(MessageAuthorPicture.beside(.agent(kept.id), agents: [kept]), .agent(kept))
        XCTAssertEqual(MessageAuthorPicture.beside(.agent(deleted), agents: [kept]), .departed)
        XCTAssertNil(MessageAuthorPicture.beside(.user, agents: [kept]))
        XCTAssertNil(MessageAuthorPicture.beside(.system, agents: [kept]))
    }

    /// Reactions name who reacted; a deleted bot was "Bot".
    func testADeletedBotIsNamedAsOne() {
        let kept = AgentRecord(displayName: "Scout")

        XCTAssertEqual(MessageAuthorPicture.name(of: .agent(kept.id), agents: [kept]), "Scout")
        XCTAssertEqual(MessageAuthorPicture.name(of: .agent(UUID()), agents: [kept]), "Deleted bot")
        XCTAssertEqual(MessageAuthorPicture.name(of: .user, agents: [kept]), "You")
        XCTAssertEqual(MessageAuthorPicture.name(of: .system, agents: [kept]), "Noodle")
    }
}
