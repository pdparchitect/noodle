// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubWire
import NoodleCore
import XCTest

@MainActor final class HubVoiceCallTests: XCTestCase {
    private final class Peer: VoiceCallPeering, @unchecked Sendable {
        var onVoice: (@Sendable ([Int16]) -> Void)?
        var onFailure: (@MainActor @Sendable () -> Void)?
        var closed = false
        func makeOffer() async throws -> String { throw LinkError("Unexpected offer") }
        func accept(answer: String) async throws {}
        func hear(_ samples: [Int16]) {}
        func close() { closed = true }
    }

    private func fixture() throws -> (TestHub, HubUser, LinkBot) {
        let hub = try TestHub(self)
        let owner = try hub.access.addUser(named: "Ada")
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        hub.access.move(owner, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: owner)
        hub.bots.watch()
        addTeardownBlock { await MainActor.run { hub.bots.stopWatching() } }
        return (hub, owner, bot)
    }

    func testRestartPreservesDeadlineWithoutRepeatingWake() throws {
        let (hub, owner, bot) = try fixture()
        let other = try hub.access.addUser(named: "Other")
        var attempts = 0
        hub.bots.onNewRing = { _, _ in attempts += 1 }
        let request = try hub.repository.requestCall(agentID: bot.id, reason: "Fixture")
        hub.bots.ringCall(of: bot.id)
        hub.bots.ringCall(of: bot.id)
        hub.bots.stopRinging(request.id)
        hub.bots.ringPendingCalls(now: request.expiresAt.addingTimeInterval(-10))
        XCTAssertEqual(attempts, 1)
        let late = hub.bots.ringingCalls(for: owner.id, now: request.expiresAt.addingTimeInterval(-2))
        XCTAssertEqual(late.first?.id, request.id)
        XCTAssertEqual(late.first?.secondsLeft, 2)
        XCTAssertTrue(hub.bots.ringingCalls(for: other.id).isEmpty)
        XCTAssertThrowsError(try hub.bots.declineCall(request.id, for: other))
        XCTAssertTrue(hub.bots.ringingCalls(for: owner.id, now: request.expiresAt).isEmpty)
        try hub.bots.declineCall(request.id, for: owner)
        hub.bots.expireCalls(at: request.expiresAt)
        let messages = try hub.repository.loadMessages(conversationID: bot.conversationID)
        XCTAssertEqual(messages.compactMap { $0.call?.unanswered }, [.declined])
    }

    func testLateAnswerIsMissedEvenBeforeTimerFires() async throws {
        let (hub, owner, bot) = try fixture()
        let past = Date().addingTimeInterval(-AgentCallLimits.ringing - 10)
        let request = try hub.repository.requestCall(agentID: bot.id, reason: "Fixture", now: past)
        hub.bots.ringCall(of: bot.id, now: past)
        hub.bots.makeCallPeer = { XCTFail("Started an expired call"); return Peer() }
        hub.bots.makeCallAudio = { _, _ in { _ in } }
        do {
            _ = try await hub.bots.startCall(.init(conversationID: bot.conversationID, answering: request.id),
                                             for: owner, send: { _ in }, sendAudio: { _ in })
            XCTFail("Accepted an expired call")
        } catch {
            XCTAssertEqual(error as? LinkError, LinkError("That call is no longer ringing."))
        }
        try hub.bots.declineCall(request.id, for: owner)
        let messages = try hub.repository.loadMessages(conversationID: bot.conversationID)
        XCTAssertEqual(messages.compactMap { $0.call?.unanswered }, [.missed])
        XCTAssertNil(hub.repository.pendingCall(agentID: bot.id))
    }

    func testLossBeforeAnswerAndFailureAfterAnswer() async throws {
        let (hub, owner, bot) = try fixture()
        let request = try hub.repository.requestCall(agentID: bot.id, reason: "Fixture")
        hub.bots.ringCall(of: bot.id)
        let peer = Peer()
        hub.bots.makeCallPeer = { peer }
        hub.bots.makeCallAudio = { _, _ in throw LinkError("No codec") }
        let start = LinkCallStart(conversationID: bot.conversationID, answering: request.id)
        for connected in [false, true] {
            do {
                _ = try await hub.bots.startCall(start, for: owner, connected: { connected },
                                                 send: { _ in }, sendAudio: { _ in })
                XCTFail("Unexpected connection")
            } catch {
                XCTAssertEqual(peer.closed, connected)
                XCTAssertEqual(hub.repository.pendingCall(agentID: bot.id) == nil, connected)
            }
        }
        let messages = try hub.repository.loadMessages(conversationID: bot.conversationID)
        XCTAssertEqual(messages.compactMap { $0.call?.unanswered }, [.missed])
    }

    /// A call with a bot its owner's plan stops lending ends and says why, and no other can start.
    func testACallEndsWithThePlanThatAllowedIt() async throws {
        final class Waiting: VoiceCallPeering, @unchecked Sendable {
            var onVoice: (@Sendable ([Int16]) -> Void)?
            var onFailure: (@MainActor @Sendable () -> Void)?
            let offering = AsyncStream<Void>.makeStream(), over = AsyncStream<Void>.makeStream()
            func makeOffer() async throws -> String {
                offering.continuation.yield()
                for await _ in over.stream { break }
                return "offer"
            }
            func accept(answer: String) async throws {}
            func hear(_ samples: [Int16]) {}
            func close() { over.continuation.yield() }
        }
        let (hub, owner, bot) = try fixture(), peer = Waiting(), start = LinkCallStart(conversationID: bot.conversationID)
        hub.bots.makeCallPeer = { peer }
        hub.bots.makeCallAudio = { _, _ in { _ in } }
        var heard: [LinkCallEvent] = []
        let calling = Task { try await hub.bots.startCall(start, for: owner, send: { heard.append($0) }, sendAudio: { _ in }) }
        for await _ in peer.offering.stream { break }
        hub.access.move(owner, to: try hub.access.addPlan(named: "Guests"))
        let agents = try hub.repository.loadAgents(), now = Date()
        hub.bots.applyPlans(agents, now: now)
        XCTAssertTrue(heard.isEmpty)
        hub.bots.applyPlans(agents, now: now.addingTimeInterval(HubBots.unlentGrace))
        XCTAssertEqual(heard, [.ended("Your plan no longer includes what this bot runs on.")])
        do { _ = try await calling.value; XCTFail("The call went on") } catch {}
        do {
            _ = try await hub.bots.startCall(start, for: try XCTUnwrap(hub.access.users.first), send: { _ in }, sendAudio: { _ in })
            XCTFail("A new call")
        } catch { XCTAssertEqual(error as? LinkError, LinkError("Your plan no longer lends Codex.")) }
    }
}
