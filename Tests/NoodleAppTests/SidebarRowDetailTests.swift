// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import NoodleCore
import HubLink
@testable import Noodle

@MainActor final class SidebarRowDetailTests: XCTestCase {
    private func fixture() throws -> StoreFixture {
        let f = try StoreFixture(); addTeardownBlock { @MainActor in f.cleanUp() }; return f
    }

    func testLatestMessageIsTheDefault() {
        XCTAssertEqual(ConversationRowDetail.standard, .latestMessage)
        XCTAssertEqual(ConversationRowDetail.allCases.map(\.name), ["Latest Message", "Description", "Status"])
    }

    func testDescriptionShowsWhatEachBotAndGroupIsFor() throws {
        let f = try fixture()
        _ = try f.repository.updateAgent(f.a, displayName: f.a.displayName, harnessIdentifier: f.a.harnessIdentifier,
                                         modelIdentifier: nil, reasoningEffort: nil, publicDescription: "Plans the release")
        f.store.reload()
        let group = try f.group(description: "Quarterly planning")
        _ = try f.repository.sendUserMessage(conversationID: f.directA.id, body: "A **violet** notebook")
        _ = try f.repository.sendUserMessage(conversationID: f.directB.id, body: "Hello Grace")
        _ = try f.repository.sendUserMessage(conversationID: group.id, body: "Hello team")
        f.store.refreshTranscripts()

        XCTAssertEqual(f.store.sidebarDetail(for: f.directA, showing: .latestMessage), "A violet notebook")
        XCTAssertEqual(f.store.sidebarDetail(for: group, showing: .latestMessage), "Hello team")

        XCTAssertEqual(f.store.sidebarDetail(for: f.directA, showing: .description), "Plans the release")
        XCTAssertEqual(f.store.sidebarDetail(for: group, showing: .description), "Quarterly planning")
        XCTAssertEqual(f.store.sidebarDetail(for: f.directB, showing: .description), "Hello Grace",
                       "A bot with no description keeps its latest message")
    }

    /// As the widgets say: the status the bot set, or else the start of its own latest reply.
    func testStatusShowsWhatABotSaysItIsDoingElseItsLatestReply() throws {
        let f = try fixture()
        _ = try f.repository.setAgentStatus("Drafting the release notes", agentID: f.a.id)
        f.store.reload()
        let group = try f.group()
        try f.repository.append(ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
                                            body: "A **violet** notebook", delivery: .delivered))
        _ = try f.repository.sendUserMessage(conversationID: f.directA.id, body: "Thanks")
        _ = try f.repository.sendUserMessage(conversationID: f.directB.id, body: "Hello Grace")
        _ = try f.repository.sendUserMessage(conversationID: group.id, body: "Hello team")
        f.store.refreshTranscripts()

        XCTAssertEqual(f.store.sidebarDetail(for: f.directA, showing: .status), "Drafting the release notes")
        XCTAssertEqual(f.store.sidebarDetail(for: f.directB, showing: .status), "Hello Grace",
                       "A bot that never replied keeps the latest message")
        XCTAssertEqual(f.store.sidebarDetail(for: group, showing: .status), "Hello team",
                       "A group, with a status per bot, keeps its latest message")

        _ = try f.repository.setAgentStatus(nil, agentID: f.a.id)
        f.store.reload()
        XCTAssertEqual(f.store.sidebarDetail(for: f.directA, showing: .status), "A violet notebook",
                       "Without a status, the bot's own latest reply, not the person's message after it")
    }

    /// A notice the app posts, such as a bot being back on its first harness, is not what was last said.
    func testTheLatestMessageSkipsTheAppsOwnNotices() throws {
        let f = try fixture()
        try f.repository.append(ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
                                            body: "The report is ready", delivery: .delivered))
        try f.repository.append(ChatMessage(conversationID: f.directA.id, author: .system,
                                            body: "Back on Claude Code", delivery: .delivered))
        f.store.refreshTranscripts()

        for detail in ConversationRowDetail.allCases {
            XCTAssertEqual(f.store.sidebarDetail(for: f.directA, showing: detail), "The report is ready", "\(detail)")
        }
    }
}
