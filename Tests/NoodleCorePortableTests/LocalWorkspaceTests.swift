// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
import XCTest

final class LocalWorkspaceTests: XCTestCase {
    @MainActor func testDelayedDraftFlushAndLeave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let writer = ConversationDrafts.Writer()
        var drafts = ConversationDrafts(repository: repository, writer: writer)
        let local = UUID(), remote = UUID()
        drafts[local].text = "one"
        drafts[local].text = "two"
        XCTAssertTrue(ConversationDrafts(repository: repository)[local].isEmpty)
        writer.flush()
        XCTAssertEqual(ConversationDrafts(repository: repository)[local].text, "two")
        drafts[remote].text = "leaving"
        drafts.forget([remote])
        drafts[local].text = "three"
        try await Task.sleep(for: .milliseconds(500))
        let restored = ConversationDrafts(repository: repository)
        XCTAssertEqual(restored[local].text, "three")
        XCTAssertTrue(restored[remote].isEmpty)
        drafts[local].text = "pending"
        drafts.clear(local)
        writer.flush()
        XCTAssertTrue(ConversationDrafts(repository: repository)[local].isEmpty)
    }

    /// Every listing asks for each bot's tasks and held calls, so they must not go through all conversations each time.
    func testTasksAndHeldCallsLookOnlyAtTheirOwnConversations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let made = WorkspaceRepository(rootURL: root)
        try made.prepare()
        let alfred = try made.createAgent(named: "Alfred").agent, oscar = try made.createAgent(named: "Oscar").agent
        let groups = try ["Offsite", "House"].map {
            try made.createGroup(named: $0, participantIDs: [alfred.id, oscar.id], existingAgents: [alfred, oscar])
        }
        for group in groups {
            _ = try made.addTask(agentID: alfred.id, title: "Venue", conversationID: group.id)
            _ = try made.addApproval(AgentApprovalRequest(agentID: alfred.id, conversationID: group.id, provider: "mail", providerTitle: "Mail",
                                                          tool: "send", input: "{}", reason: "To book it"))
        }
        let repository = WorkspaceRepository(rootURL: root)
        for id in [alfred.id, oscar.id] {
            XCTAssertEqual(try repository.currentTasks(agentID: id).count, id == alfred.id ? 2 : 0)
            XCTAssertEqual(try repository.currentApprovals(agentID: id).count, id == alfred.id ? 2 : 0)
        }
        XCTAssertEqual(repository.conversationRecords.reads, 0)
        try repository.deleteConversation(id: groups[0].id)
        XCTAssertEqual(try repository.currentTasks(agentID: alfred.id).map(\.conversationID), [groups[1].id])
        XCTAssertEqual(try repository.currentApprovals(agentID: alfred.id).map(\.conversationID), [groups[1].id])
    }

    func testDraftAbsenceRestartsAfterChatReturns() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let first = UUID(), second = UUID(), now = Date()
        var drafts = ConversationDrafts(repository: repository)
        drafts[first].text = "again"
        drafts[second].text = "gone"
        try drafts.prune(present: [], now: now)
        try drafts.prune(present: [first], now: now.addingTimeInterval(89 * 86400))
        XCTAssertTrue(drafts.hasContent)
        try drafts.prune(present: [], now: now.addingTimeInterval(90 * 86400))
        let restored = ConversationDrafts(repository: repository)
        XCTAssertEqual(restored[first].text, "again")
        XCTAssertTrue(restored[second].isEmpty)
        XCTAssertTrue(drafts[second].isEmpty)
    }

    func testDraftRestartMissingAttachmentAndClear() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let first = UUID(), second = UUID()
        let file = ConversationAttachment(conversationID: first, originalFilename: "one.txt",
                                          storedFilename: "one.txt", mediaType: "text/plain", byteCount: 0)
        let url = repository.attachmentFileURL(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        var drafts = ConversationDrafts(repository: repository)
        drafts[first].text = "Keep this\n  text"
        drafts[first].attachments = [file]
        drafts[second].text = "Another chat"
        var next = ConversationDrafts(repository: repository)
        XCTAssertEqual(next[first].attachments, [file])
        XCTAssertNil(next.notice)
        next.clear(second)
        try FileManager.default.removeItem(at: url)
        let final = ConversationDrafts(repository: repository)
        XCTAssertEqual(final[first].text, "Keep this\n  text")
        XCTAssertTrue(final[first].attachments.isEmpty)
        XCTAssertTrue(final[second].isEmpty)
        XCTAssertEqual(final.notice, ConversationDrafts.missingFileNote)
        XCTAssertNil(ConversationDrafts(repository: repository).notice)
    }

    func testCreatesAndReopensABotAndGroupInProcess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NoodleLocal-\(UUID())", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let repository = WorkspaceRepository(rootURL: root)
        let workspace = try repository.createAgent(named: "Local Bot", harnessIdentifier: "claude-code")
        let bot = workspace.agent
        let group = try repository.createGroup(named: "Local Group", participantIDs: [bot.id], existingAgents: [bot])
        let message = try repository.sendUserMessage(conversationID: group.id, body: "A local message")

        let reopened = WorkspaceRepository(rootURL: root)
        XCTAssertEqual(try reopened.loadAgents().map(\.id), [bot.id])
        XCTAssertEqual(try reopened.loadConversations().first { $0.id == group.id }?.participantIDs, [bot.id])
        XCTAssertTrue(try reopened.loadMessages(conversationID: group.id).contains { $0.id == message.id })

        #if os(Windows)
        let directory = reopened.storage(for: bot.id).workspace
        let instructions = try WorkspaceMailbox(workspace: directory, path: "")
        XCTAssertNil(instructions.linkDestination("CLAUDE.md"))
        XCTAssertEqual(try instructions.read("CLAUDE.md", limit: 1_024), Data("@AGENTS.md\n".utf8))
        let claude = try WorkspaceMailbox(workspace: directory, path: ".claude/skills/messenger")
        let source = try WorkspaceMailbox(workspace: directory, path: ".agents/skills/messenger")
        XCTAssertEqual(try claude.read("SKILL.md", limit: 1_048_576), try source.read("SKILL.md", limit: 1_048_576))

        try reopened.updateAgentBackstory(bot, backstory: "Updated local instructions")
        try reopened.synchronizeAgentWorkspace(bot)
        XCTAssertTrue(String(decoding: try instructions.read("AGENTS.md", limit: 1_048_576), as: UTF8.self)
            .contains("Updated local instructions"))
        XCTAssertEqual(try instructions.read("CLAUDE.md", limit: 1_024), Data("@AGENTS.md\n".utf8))

        let authored = Data("My own Claude instructions.\n".utf8)
        try instructions.writeData(authored, named: "CLAUDE.md")
        try reopened.synchronizeAgentWorkspace(bot)
        XCTAssertEqual(try instructions.read("CLAUDE.md", limit: 1_024), authored)
        #endif
    }
}
