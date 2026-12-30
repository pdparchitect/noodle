// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
import XCTest

/// Files and secrets shared with an agent privately, as in Noodle.
@MainActor final class PrivateShareTests: XCTestCase {
    func testSharingWithAnAgentAnsweringItAndTakingItBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RookShares-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RookModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let agent = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let direct = try XCTUnwrap(model.directConversation(of: agent))
        XCTAssertEqual(model.privateSharePartner(in: direct)?.id, agent.id)
        XCTAssertNil(model.privateSharePartner(in: BotConversation(displayName: "Team", kind: .group, participantIDs: [agent.id])))

        try await model.privateShares.share([.init(name: "API_KEY", secret: "k-9931")], with: agent.id, for: .hour)
        let message = try XCTUnwrap(model.repository.loadMessages(conversationID: direct.id).last)
        XCTAssertFalse(message.body.contains("k-9931"))
        XCTAssertEqual(model.privateShares.share(for: message, of: agent.id)?.state, .shared)
        model.privateShares.end(try XCTUnwrap(message.share), of: agent.id)
        XCTAssertEqual(model.privateShares.share(for: message, of: agent.id)?.state, .removed)

        let request = try model.privateShares.kept.request([("PIN", .secret)], reason: "To sign in", by: agent.id)
        try await model.privateShares.share([.init(name: "PIN", secret: "42")], with: agent.id, answering: request.id, for: .once)
        XCTAssertEqual(model.privateShares.kept.shares(of: agent.id).last?.state, .shared)
    }

    /// A phone paired with this Mac shares into the same place its agents read from.
    func testDevicesShareWhereAgentsRead() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RookShares-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RookModel(root: root, messenger: nil, isScripted: true)
        XCTAssertTrue(model.thisMac.shares === model.privateShares.kept)
    }
}
