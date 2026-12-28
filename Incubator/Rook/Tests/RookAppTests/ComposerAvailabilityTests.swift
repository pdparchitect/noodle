// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
import XCTest

/// As in Noodle, the message field says why nothing can be sent: the agent, or every agent of a group, is archived.
@MainActor final class ComposerAvailabilityTests: XCTestCase {
    func testArchivedAgentsSayWhyTheMessageFieldIsOff() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RookComposer-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RookModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let group = try model.createGroup(name: "Triage", description: nil, members: [avery.id])
        let direct = try XCTUnwrap(model.directConversation(of: avery))
        XCTAssertNil(model.composerUnavailableReason(for: direct))
        XCTAssertNil(model.composerUnavailableReason(for: group))

        _ = try model.repository.setAgentArchived(true, agentID: avery.id)
        model.reload()
        XCTAssertEqual(model.composerUnavailableReason(for: direct), "Avery is archived")
        XCTAssertEqual(model.composerUnavailableReason(for: try XCTUnwrap(model.conversation(group.id))),
                       "Every agent in this group is archived")
    }

    /// Reply, from an agent's profile in a group, addresses the agent at the start of the message, as in Noodle.
    func testReplyAddressesTheAgentInTheDraft() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RookReply-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RookModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let group = try model.createGroup(name: "Triage", description: nil, members: [avery.id])
        model.drafts[group.id].text = "check the logs"
        model.reply(to: avery, in: group.id)
        XCTAssertEqual(model.drafts[group.id].text, "Avery, check the logs")
    }
}
