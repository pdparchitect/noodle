// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    /// Ask… sends the person's words to the direct conversation of the agent who recorded the record, not to its
    /// Investigation, with the record as an annotation quoting it.
    func testAskingSendsToTheAgentWhoRecordedIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionAsk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let agent = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let investigation = try model.open(.init(title: "Orders", staff: [agent.id]))
        try model.store.updateCase(investigation.id, by: .agent(agent.id)) { record, _ in
            record.record(entity: .service, name: "Portal", detail: nil, by: .agent(agent.id), at: Date())
            return ((), "setup", "")
        }
        model.reload()
        let question = try XCTUnwrap(model.assets.first?.questions.first)
        let direct = try XCTUnwrap(model.directConversation(of: agent))
        let original = model.messages(in: direct.id).count
        let inInvestigation = model.messages(in: investigation.id).count
        XCTAssertThrowsError(try model.ask("  \n ", about: question))
        try model.ask("Where did you see it?", about: question)
        XCTAssertEqual(model.messages(in: direct.id).count, original + 1)
        let sent = try XCTUnwrap(model.messages(in: direct.id).last)
        XCTAssertEqual(sent.body, "Where did you see it?")
        let note = try XCTUnwrap(model.files(of: sent).first?.annotation)
        XCTAssertEqual(model.files(of: sent).count, 1)
        XCTAssertEqual(note.quote, question.summary)
        let source = try XCTUnwrap(model.attachment(note.sourceAttachmentID, in: direct.id))
        let record = try String(contentsOf: model.attachmentFileURL(source), encoding: .utf8)
        XCTAssertEqual(record, question.record)
        XCTAssertEqual(CaseQuestion.question, "What else do you know about it, and what is it based on?")
        XCTAssertEqual(model.messages(in: investigation.id).count, inInvestigation)

        _ = try model.repository.setAgentArchived(true, agentID: agent.id)
        model.reload()
        XCTAssertEqual(model.askProblem(question), "Avery is archived")
        XCTAssertThrowsError(try model.ask("Still there?", about: question))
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
