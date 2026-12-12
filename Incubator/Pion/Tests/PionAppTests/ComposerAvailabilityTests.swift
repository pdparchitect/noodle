import NoodleCore
import PionCore
import XCTest

/// As in Noodle, the message field says why nothing can be sent: the agent, or every agent of a group, is archived.
@MainActor final class ComposerAvailabilityTests: XCTestCase {
    func testAccessReviewSendsOnlyEditedTextToItsOwnOpenInvestigation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionReview-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let agent = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let target = try model.open(.init(title: "Orders", staff: [agent.id]))
        let other = try model.open(.init(title: "Shipping", staff: [agent.id]))
        let actor = CaseActor.champion("Ada")
        try model.store.updateCase(target.id, by: actor) { record, _ in
            let asset = record.record(entity: .service, name: "Portal", detail: nil, by: actor, at: Date())
            try record.record(mark: asset.id, entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: actor, at: Date())
            return ((), "setup", "")
        }
        model.reload()
        model.selection = other.id
        model.drafts[target.id].text = "Keep this draft"
        let review = try XCTUnwrap(model.threatModel.reviewRequests.first)
        let original = model.messages(in: target.id).count
        let unrelated = model.messages(in: other.id).count
        XCTAssertThrowsError(try model.sendAccessReview("  \n ", to: review))
        XCTAssertEqual(model.messages(in: target.id).count, original)
        try model.sendAccessReview("My own question", to: review)
        XCTAssertEqual(model.messages(in: target.id).count, original + 1)
        XCTAssertEqual(model.messages(in: target.id).last?.body, "My own question")
        XCTAssertEqual(model.messages(in: other.id).count, unrelated)
        XCTAssertEqual(model.drafts[target.id].text, "Keep this draft")
        try model.store.setStatus(.closed, of: target.id, by: actor, outcome: .resolved)
        XCTAssertThrowsError(try model.sendAccessReview("Late message", to: review))
        XCTAssertEqual(model.messages(in: target.id).count, original + 1)
    }

    func testArchivedAgentsSayWhyTheMessageFieldIsOff() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionComposer-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionReply-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let group = try model.createGroup(name: "Triage", description: nil, members: [avery.id])
        model.drafts[group.id].text = "check the logs"
        model.reply(to: avery, in: group.id)
        XCTAssertEqual(model.drafts[group.id].text, "Avery, check the logs")
    }
}
