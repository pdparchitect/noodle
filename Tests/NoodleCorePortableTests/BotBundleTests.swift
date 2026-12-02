import Foundation
import NoodleCore
import XCTest

/// A bot packed to move to another machine takes its own files and conversation under its own ID, and leaves its
/// harness's logins, sessions and caches behind.
final class BotBundleTests: XCTestCase {
    private func repository(_ name: String) throws -> WorkspaceRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-bot-bundle-\(name)-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        return repository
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

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-bundles-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let bundle = try mac.exportBot(diego.id, into: folder)
        XCTAssertEqual(bundle.lastPathComponent, "Diego.\(BotBundle.fileExtension)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: mac.storage(for: diego.id).package.path), "Exporting moves nothing yet")

        let server = try repository("server")
        let moved = try server.importBot(from: bundle)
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

        XCTAssertThrowsError(try server.importBot(from: bundle), "A bot with its ID is there already")
        XCTAssertEqual(try mac.exportBot(diego.id, into: folder).lastPathComponent, "Diego 2.\(BotBundle.fileExtension)")
    }
}
