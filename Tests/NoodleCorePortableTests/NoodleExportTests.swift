// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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

    /// A bundle's name is safe as a file name on the Mac, Linux and Windows alike, so an export made anywhere can be
    /// saved and moved anywhere: Windows refuses a colon, a trailing dot and a device's name such as CON.
    func testAnExportIsNamedSafelyForEveryPlatform() throws {
        XCTAssertEqual(NoodleExport.safeFileName("Diego"), "Diego")
        XCTAssertEqual(NoodleExport.safeFileName("CBK Dev"), "CBK Dev")
        XCTAssertEqual(NoodleExport.safeFileName("Zo\u{EB}'s caf\u{E9} #2 (beta) \u{1F680}"), "Zo\u{EB}'s caf\u{E9} #2 (beta) \u{1F680}")
        XCTAssertEqual(NoodleExport.safeFileName("v1.2"), "v1.2")

        XCTAssertEqual(NoodleExport.safeFileName("Research: Q4"), "Research Q4")
        XCTAssertEqual(NoodleExport.safeFileName("A/B Team"), "A-B Team")
        XCTAssertEqual(NoodleExport.safeFileName("Front\\Back"), "Front-Back")
        XCTAssertEqual(NoodleExport.safeFileName("What? <draft> \"final\" *|*"), "What draft final")
        XCTAssertEqual(NoodleExport.safeFileName("Line\nbreak\ttab\u{7F}end"), "Line break tab end")
        for scalar: Unicode.Scalar in ["\\", "/", ":", "*", "?", "\"", "<", ">", "|", "\u{0}", "\u{1F}"] {
            XCTAssertFalse(NoodleExport.safeFileName("a\(scalar)b").unicodeScalars.contains(scalar), "U+\(scalar.value)")
        }

        XCTAssertEqual(NoodleExport.safeFileName("Theo."), "Theo")
        XCTAssertEqual(NoodleExport.safeFileName("Theo "), "Theo")
        XCTAssertEqual(NoodleExport.safeFileName("Theo . . "), "Theo")
        XCTAssertEqual(NoodleExport.safeFileName(" .hidden"), "hidden")

        XCTAssertEqual(NoodleExport.safeFileName("CON"), "CON_")
        XCTAssertEqual(NoodleExport.safeFileName("com1"), "com1_")
        XCTAssertEqual(NoodleExport.safeFileName("Lpt9"), "Lpt9_")
        XCTAssertEqual(NoodleExport.safeFileName("nul.backup"), "nul_.backup")
        XCTAssertEqual(NoodleExport.safeFileName("aux:"), "aux_")
        XCTAssertEqual(NoodleExport.safeFileName("CONSOLE"), "CONSOLE")
        XCTAssertEqual(NoodleExport.safeFileName("COM10"), "COM10")

        XCTAssertEqual(NoodleExport.safeFileName(""), "Export")
        XCTAssertEqual(NoodleExport.safeFileName("???"), "Export")
        XCTAssertEqual(NoodleExport.safeFileName(" . "), "Export")

        XCTAssertEqual(NoodleExport.safeFileName(String(repeating: "a", count: 300)), String(repeating: "a", count: 120))
        let accented = NoodleExport.safeFileName(String(repeating: "\u{E9}", count: 300))
        XCTAssertEqual(accented, String(repeating: "\u{E9}", count: 60), "Cut by bytes, never inside a character")
        XCTAssertEqual(NoodleExport.safeFileName(String(repeating: "a", count: 119) + " b"), String(repeating: "a", count: 119),
                       "No space is left where it was cut")

        let mac = try repository("mac")
        let research = try mac.createAgent(named: "Research: Q4.", harnessIdentifier: "codex").agent
        let bundle = try mac.export(bots: [research.id], groups: [], into: folder())
        XCTAssertEqual(bundle.lastPathComponent, "Research Q4.\(NoodleExport.fileExtension)")
        let server = try repository("server")
        XCTAssertEqual(try server.importExport(from: bundle).bots.map(\.displayName), ["Research: Q4."], "Its name inside is unchanged")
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
