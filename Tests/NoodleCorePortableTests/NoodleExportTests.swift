import Foundation
import NoodleCore
import XCTest

/// Bots and groups packed in one export to move to another machine: each under its own ID, a bot with its own files and
/// conversation, a group with its messages; its harness's logins, sessions and caches stay behind.
final class NoodleExportTests: XCTestCase {
    private func repository(_ name: String) throws -> WorkspaceRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-export-\(name)-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        return repository
    }

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-exports-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testABotMovesWithItsFilesAndConversationAndLeavesItsLoginsBehind() throws {
        let mac = try repository("mac")
        let created = try mac.createAgent(named: "Diego", harnessIdentifier: "claude-code", modelIdentifier: "opus",
                                          reasoningEffort: "high", backstory: "Builds CBK.")
        let diego = created.agent, layout = mac.storage(for: diego.id)
        try write("Remember the release.", to: layout.workspace.appendingPathComponent("memory.md"))
        try write("notes", to: layout.workspace.appendingPathComponent("notes/plan.md"))
        try write("token", to: layout.workspace.appendingPathComponent(".noodle/home/.claude/.credentials.json"))
        try write("cache", to: layout.workspace.appendingPathComponent(".noodle/tmp/scratch"))
        try write("{}", to: layout.runtime.appendingPathComponent("claude-runtime.json"))
        let said = try mac.sendUserMessage(conversationID: created.conversation.id, body: "Ship it.")

        let folder = folder()
        let bundle = try mac.export(bots: [diego.id], groups: [], into: folder)
        XCTAssertEqual(bundle.lastPathComponent, "Diego.\(NoodleExport.fileExtension)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: mac.storage(for: diego.id).package.path), "Exporting moves nothing yet")

        let server = try repository("server")
        let moved = try XCTUnwrap(server.importExport(from: bundle).bots.first)
        XCTAssertEqual(moved.id, diego.id)
        XCTAssertEqual(moved.displayName, "Diego")
        XCTAssertEqual(moved.modelIdentifier, "opus")
        XCTAssertEqual(try server.loadAgentBackstory(moved), "Builds CBK.")
        let there = server.storage(for: diego.id)
        XCTAssertEqual(try String(contentsOf: there.workspace.appendingPathComponent("memory.md"), encoding: .utf8), "Remember the release.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: there.workspace.appendingPathComponent("notes/plan.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: there.workspace.appendingPathComponent("AGENTS.md").path),
                      "Its instructions are written again where it lands")
        for left in [".noodle/home", ".noodle/tmp"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: there.workspace.appendingPathComponent(left).path), left)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: there.runtime.appendingPathComponent("claude-runtime.json").path))
        XCTAssertTrue(try server.loadMessages(conversationID: created.conversation.id).contains { $0.id == said.id })
        XCTAssertEqual(try server.loadConversations().first { $0.id == created.conversation.id }?.participantIDs, [diego.id])

        XCTAssertThrowsError(try server.importExport(from: bundle), "A bot with its ID is there already")
        XCTAssertEqual(try mac.export(bots: [diego.id], groups: [], into: folder).lastPathComponent,
                       "Diego 2.\(NoodleExport.fileExtension)")
    }

    /// A group goes in the same export as its bots, which it brings even when they were not chosen, and arrives with
    /// its messages and lead; the folders it shared on this Mac stay behind.
    func testAGroupMovesWithItsBotsAndMessagesInOneExport() throws {
        let mac = try repository("mac")
        let theo = try mac.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let diego = try mac.createAgent(named: "Diego", harnessIdentifier: "codex").agent
        let shared = folder()
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let group = try mac.createGroup(named: "CBK Dev", participantIDs: [theo.id, diego.id], existingAgents: mac.loadAgents(),
                                        folders: [AgentFolder(path: shared.path, writable: true)], leadID: theo.id)
        let said = try mac.sendAgentMessage(agentID: diego.id, conversationID: group.id, body: "Branch is green.")

        let bundle = try mac.export(bots: [theo.id], groups: [group.id], into: folder())
        XCTAssertEqual(bundle.lastPathComponent, "CBK Dev.\(NoodleExport.fileExtension)")

        let server = try repository("server")
        let contents = try server.importExport(from: bundle)
        XCTAssertEqual(Set(contents.bots.map(\.id)), [theo.id, diego.id], "Diego comes with his group")
        XCTAssertEqual(contents.groups.map(\.id), [group.id])
        let arrived = try XCTUnwrap(server.loadConversations().first { $0.id == group.id })
        XCTAssertEqual(Set(arrived.participantIDs), [theo.id, diego.id])
        XCTAssertEqual(arrived.lead, theo.id)
        XCTAssertNil(arrived.folders, "This Mac's folders are not there")
        XCTAssertEqual(try server.loadMessages(conversationID: group.id).first { $0.id == said.id }?.author, .agent(diego.id))
    }

    /// Nothing of an export lands when any of it is there already.
    func testAnExportLandsWholeOrNotAtAll() throws {
        let mac = try repository("mac")
        let theo = try mac.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let diego = try mac.createAgent(named: "Diego", harnessIdentifier: "codex").agent
        let group = try mac.createGroup(named: "CBK Dev", participantIDs: [theo.id, diego.id], existingAgents: mac.loadAgents())
        let server = try repository("server")
        _ = try server.importExport(from: mac.export(bots: [diego.id], groups: [], into: folder()))

        XCTAssertThrowsError(try server.importExport(from: mac.export(bots: [], groups: [group.id], into: folder()))) {
            XCTAssertEqual($0.localizedDescription, "Diego is here already. Delete it here first to import this.")
        }
        XCTAssertFalse(try server.loadAgents().contains { $0.id == theo.id })
        XCTAssertFalse(try server.loadConversations().contains { $0.id == group.id })
    }

    /// Moving out archives the bots and groups packed, marked as moved, so none runs in two places.
    func testMovingOutArchivesWhatWasPacked() throws {
        let mac = try repository("mac")
        let theo = try mac.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let group = try mac.createGroup(named: "CBK Dev", participantIDs: [theo.id], existingAgents: mac.loadAgents())
        _ = try mac.moveOut(bots: [], groups: [group.id], into: folder())
        XCTAssertTrue(mac.isMovedOut(theo.id))
        XCTAssertNotNil(try mac.loadConversations().first { $0.id == group.id }?.archivedAt)
    }

    /// The groups an export can take: every member among the bots that can go, and none kept for another device.
    func testOnlyGroupsWhoseBotsCanAllGoCanBeExported() throws {
        let mac = try repository("mac")
        let theo = try mac.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let diego = try mac.createAgent(named: "Diego", harnessIdentifier: "codex").agent
        let both = try mac.createGroup(named: "Both", participantIDs: [theo.id, diego.id], existingAgents: mac.loadAgents())
        let solo = try mac.createGroup(named: "Solo", participantIDs: [theo.id], existingAgents: mac.loadAgents())
        let archived = try mac.createGroup(named: "Old", participantIDs: [theo.id], existingAgents: mac.loadAgents())
        try mac.setConversationArchived(true, conversationID: archived.id)
        let groups = NoodleExport.groups(in: try mac.loadConversations(), movable: [theo.id])
        XCTAssertEqual(groups.map(\.id), [solo.id])
        XCTAssertFalse(groups.contains { $0.id == both.id })
    }
}
