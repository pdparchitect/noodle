// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import Noodle
import NoodleCore
import XCTest

/// A reload runs on the main thread, so it reads only the conversations that changed.
@MainActor final class StoreReloadTests: XCTestCase {
    /// Makes the transcript unreadable without changing its size or date: reading it again fails.
    private func spoil(_ conversation: BotConversation, in repository: WorkspaceRepository) throws {
        let file = repository.conversationDirectory(id: conversation.id).appendingPathComponent("messages.json")
        var before = stat()
        XCTAssertEqual(lstat(file.path, &before), 0)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: "x"), count: Int(before.st_size)))
        try handle.close()
        var times = [before.st_atimespec, before.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, file.path, &times, 0), 0)
    }

    func testReloadLeavesUnchangedTranscriptsUnread() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let kept = try f.repository.sendAgentMessage(agentID: f.a.id, conversationID: f.directA.id, body: "Kept")
        f.store.refreshTranscripts()
        try spoil(f.directA, in: f.repository)
        let new = try f.repository.sendAgentMessage(agentID: f.b.id, conversationID: f.directB.id, body: "New")

        f.store.reload()

        XCTAssertNil(f.store.errorMessage)
        XCTAssertEqual(f.store.messages(for: f.directA).map(\.id), [kept.id])
        XCTAssertEqual(f.store.messages(for: f.directB).map(\.id), [new.id])
    }

    /// A change on a Hub reads no transcript on the main thread, and what a bot said meanwhile still arrives as unread.
    func testAHubsChangeLeavesTranscriptsToTheBackground() async throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let message = try f.repository.sendAgentMessage(agentID: f.b.id, conversationID: f.directB.id, body: "New")
        f.store.selectedConversationID = f.directA.id

        let reading = f.store.hubBotsChanged()

        XCTAssertTrue(f.store.messages(for: f.directB).isEmpty)
        await reading.value
        XCTAssertEqual(f.store.messages(for: f.directB).map(\.id), [message.id])
        XCTAssertTrue(f.store.hasUnreadMessages(in: f.directB))
    }

    func testAHubBotsStatusAndTasksShowWithoutAReload() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        try spoil(f.directA, in: f.repository)
        _ = try f.repository.setAgentStatus("Polishing silver", agentID: f.a.id)
        let task = AgentTask(id: UUID(), title: "Silver", state: .open, conversationID: f.directA.id, createdAt: Date(), updatedAt: Date())
        _ = try f.repository.replaceTasks(agentID: f.a.id, with: [task])

        f.store.hubBotChanged(f.a.id)

        XCTAssertEqual(f.store.agents.first { $0.id == f.a.id }?.status, "Polishing silver")
        XCTAssertEqual(f.store.tasksByAgent[f.a.id]?.map(\.title), ["Silver"])
        XCTAssertNil(f.store.errorMessage)
    }
}
