// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

final class LocalWorkspaceTests: XCTestCase {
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
