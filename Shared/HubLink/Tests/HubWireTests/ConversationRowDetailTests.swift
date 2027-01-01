// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class ConversationRowDetailTests: XCTestCase {
    func testToolCardStateChangesWithTheSameMessageAndFallbackBody() {
        let bot = UUID(), chat = UUID(), now = Date()
        var row = LinkMessage(id: UUID(), conversationID: chat, author: .bot(bot),
                              body: "Please connect Gmail. Find a receipt.", createdAt: now, delivered: true)
        for state in [LinkToolRequest.State.waiting, .connected, .declined, .withdrawn, .expired] {
            row.toolRequest = LinkToolRequest(id: row.id, botID: bot, conversationID: chat, catalogueID: "gmail",
                name: "Gmail", summary: "", iconName: "", reason: "Find a receipt.", createdAt: now,
                expiresAt: now.addingTimeInterval(3600), state: state)
            let expected = state == .waiting ? "Wants to Use Gmail" : "Asked to use Gmail"
            for detail in [ConversationRowDetail.latestMessage, .status] {
                XCTAssertEqual(detail.line(isGroup: false, about: "", status: nil, messages: [row]), expected)
                XCTAssertEqual(detail.line(isGroup: true, about: "", status: nil, messages: [row]), expected)
            }
        }
        row.toolRequest = nil
        XCTAssertEqual(ConversationRowDetail.latestMessage.line(isGroup: false, about: "", status: nil, messages: [row]), row.body)
    }

    func testLatestMessageIsTheDefaultOfThreeChoices() {
        XCTAssertEqual(ConversationRowDetail.standard, .latestMessage)
        XCTAssertEqual(ConversationRowDetail.key, "sidebarRowDetail")
        XCTAssertEqual(ConversationRowDetail.allCases.map(\.name), ["Latest Message", "Description", "Status"])
        XCTAssertEqual(ConversationRowDetail.allCases.map(\.menuName), ["Show Latest Message", "Show Description", "Show Status"])
    }

    func testEachChoiceFallsBackToTheLatestMessage() {
        func line(_ detail: ConversationRowDetail, isGroup: Bool = false, description: String? = nil,
                  status: String? = nil, reply: String? = nil) -> String {
            detail.line(isGroup: isGroup, description: description, status: status, latestReply: { reply },
                        latestMessage: "Thanks")
        }
        XCTAssertEqual(line(.latestMessage, description: "Plans", status: "Busy", reply: "Done"), "Thanks")

        XCTAssertEqual(line(.description, description: " Plans the release\n"), "Plans the release")
        XCTAssertEqual(line(.description, description: "  "), "Thanks")

        XCTAssertEqual(line(.status, status: "Drafting notes", reply: "Done"), "Drafting notes")
        XCTAssertEqual(line(.status, reply: "Done"), "Done", "The bot's own reply, not the person's message after it")
        XCTAssertEqual(line(.status, reply: " "), "Thanks")
        XCTAssertEqual(line(.status, isGroup: true, status: "Busy", reply: "Done"), "Thanks",
                       "A group has a status per bot, so it keeps its latest message")
    }
    func testCompactLinesSimplifyMarkdownBeforeTruncation() {
        let reply = "**Done:** the test script for [Noodle](https://usenoodle.app) is `ready`."
        for detail in ConversationRowDetail.allCases {
            XCTAssertEqual(detail.line(isGroup: false, description: reply, status: reply,
                                       latestReply: { reply }, latestMessage: reply),
                           "Done: the test script for Noodle is ready.", "\(detail)")
        }
        XCTAssertEqual(ConversationRowDetail.status.line(isGroup: false, description: nil, status: "```",
                        latestReply: { "# Ready\n- **First** item\n- `Second` item" }, latestMessage: "Fallback"),
                       "Ready First item Second item")
        XCTAssertEqual(ConversationRowDetail.status.line(isGroup: true, description: nil, status: reply,
                        latestReply: { reply }, latestMessage: "**Group** update"), "Group update")
    }

    /// A Hub conversation's line, as Mobile and Windows read it from the messages the device has: the Hub's own notices
    /// are left out, the status falls back to the start of the bot's latest reply, and a conversation with no messages
    /// says what the bot is for.
    func testHubConversationLineFromItsMessages() {
        let conversation = UUID(), bot = UUID()
        func message(_ author: LinkMessage.Author, _ body: String) -> LinkMessage {
            LinkMessage(id: UUID(), conversationID: conversation, author: author, body: body, createdAt: Date(), delivered: true)
        }
        let messages = [message(.you, "Plan the week"), message(.bot(bot), "**Drafted**  the\nplan"), message(.you, "Thanks"),
                        message(.system, "Back on Claude Code")]
        func line(_ detail: ConversationRowDetail, isGroup: Bool = false, status: String? = nil,
                  messages: [LinkMessage] = messages) -> String {
            detail.line(isGroup: isGroup, about: "Plans the release", status: status, messages: messages)
        }
        XCTAssertEqual(line(.latestMessage), "Thanks")
        XCTAssertEqual(line(.description), "Plans the release")
        XCTAssertEqual(line(.status, status: "Drafting notes"), "Drafting notes")
        XCTAssertEqual(line(.status), "Drafted the plan")
        XCTAssertEqual(line(.status, isGroup: true, status: "Busy"), "Thanks")
        XCTAssertEqual(line(.latestMessage, messages: []), "Plans the release")
        XCTAssertEqual(line(.status, messages: [message(.system, "Back on Claude Code")]), "Plans the release")
    }
}
