// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubMac
import NoodleCore
@testable import Noodle
@testable import NoodleRuntime
import XCTest

/// Sharing privately from a conversation with a bot on this Mac.
@MainActor final class PrivateShareStoreTests: XCTestCase {
    func testAShareShowsOnItsMessageAnswersARequestAndEnds() async throws {
        let fixture = try RuntimeCoordinatorFixture()
        defer { fixture.cleanUp() }
        let agent = try fixture.agent("Oscar", harness: .grokBuild)
        let store = NoodleStore(repository: fixture.repository, runtime: fixture.runtime, connectsServices: false)
        defer { store.stopMonitoring() }
        let conversation = try XCTUnwrap(store.conversations.first { $0.kind == .direct && $0.participantIDs == [agent.id] })
        try await store.privateShares.share([.init(name: "API_KEY", secret: "k-9931")], with: agent.id, for: .hour)
        let message = try XCTUnwrap(store.messagesByConversation[conversation.id]?.last)
        XCTAssertFalse(message.body.contains("k-9931"))
        XCTAssertEqual(store.privateShares.share(for: message, of: agent.id)?.state, .shared)
        store.privateShares.end(try XCTUnwrap(message.share), of: agent.id)
        XCTAssertEqual(store.privateShares.share(for: message, of: agent.id)?.state, .removed)

        let request = try store.privateShares.kept.request([("PIN", .secret)], reason: "To sign in", by: agent.id)
        try await store.privateShares.share([.init(name: "PIN", secret: "42")], with: agent.id, answering: request.id, for: .once)
        XCTAssertEqual(store.privateShares.kept.shares(of: agent.id).first { $0.id == request.id }?.state, .shared)
    }

    func testOnlyAPersonsOwnConversationWithABotCanShare() throws {
        let fixture = try RuntimeCoordinatorFixture()
        defer { fixture.cleanUp() }
        let agent = try fixture.agent("Oscar", harness: .grokBuild)
        let store = NoodleStore(repository: fixture.repository, runtime: fixture.runtime, connectsServices: false)
        defer { store.stopMonitoring() }
        let group = BotConversation(displayName: "Team", kind: .group, participantIDs: [agent.id])
        XCTAssertNil(store.privateSharePartner(in: group))
    }
}
