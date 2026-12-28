// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleRuntime

@MainActor final class PausedBotTests: XCTestCase {
    func testPauseSummaryNamesTheReasonOnlyWhileTheBotWaitsForKick() {
        let id = UUID()
        func summary(_ phase: AgentRuntimePhase, _ failure: AgentRuntimeFailure? = nil) -> String? {
            AgentRuntimeSnapshot(agentID: id, phase: phase, detail: "Long detail", failure: failure).pauseSummary
        }
        XCTAssertEqual(summary(.failed, .recoveryFailed), "Paused: recovery interrupted")
        XCTAssertEqual(summary(.failed, .missingSession("s")), "Paused: session missing")
        XCTAssertEqual(summary(.failed, .usageLimit), "Paused: usage limit reached")
        XCTAssertEqual(summary(.failed, .authenticationRequired), "Paused: sign-in needed")
        XCTAssertEqual(summary(.failed, .safetyStop), "Paused: safety stop")
        XCTAssertEqual(summary(.failed), "Stopped")
        for phase in [AgentRuntimePhase.offline, .starting, .ready, .working] {
            XCTAssertNil(summary(phase, .recoveryFailed), "\(phase)")
        }
    }

    func testConversationsOfAPausedBotSayWhyAndOfferKick() throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        let group = try f.group()
        let ada = try f.runtime.start(f.a)
        try f.runtime.start(f.b)
        XCTAssertNil(f.store.pauseSummary(for: f.directA))
        XCTAssertTrue(f.store.agentsWaitingForKick(in: group).isEmpty)

        ada.transition(.failed, failure: .recoveryFailed)
        XCTAssertEqual(f.store.pauseSummary(for: f.directA), "Paused: recovery interrupted")
        XCTAssertEqual(f.store.agentsWaitingForKick(in: f.directA).map(\.id), [f.a.id])
        XCTAssertNil(f.store.pauseSummary(for: f.directB))
        XCTAssertEqual(f.store.pauseSummary(for: group), "Paused: Ada")
        XCTAssertEqual(f.store.agentsWaitingForKick(in: group).map(\.id), [f.a.id])

        ada.transition(.ready)
        XCTAssertNil(f.store.pauseSummary(for: f.directA))
        XCTAssertNil(f.store.pauseSummary(for: group))
    }

    /// Suspended is a state the person chose, a usage limit passes by itself, and the rest wait for the person:
    /// each reads differently, and a group reads as its most pressing bot.
    func testPausesReadBySuspendedPassingOrNeedingThePerson() throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        let group = try f.group()
        let ada = try f.runtime.start(f.a)
        try f.runtime.start(f.b)
        f.store.setSuspended(until: Date().addingTimeInterval(3600), agentID: f.b.id)
        XCTAssertEqual(f.store.pause(of: f.directB)?.tone, .suspended)
        XCTAssertEqual(f.store.pause(of: group)?.tone, .suspended)

        ada.transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.store.pause(of: f.directA)?.tone, .passing)
        XCTAssertEqual(f.store.pause(of: group)?.tone, .passing)

        ada.transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(f.store.pause(of: f.directA)?.tone, .attention)
        XCTAssertEqual(f.store.pause(of: group)?.tone, .attention)
    }

    func testPauseThatWaitsForKickIsAnnouncedOncePerPause() throws {
        let f = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        let agent = try f.agent(), process = try f.start(agent)
        var announced: [UUID] = []
        f.runtime.onPaused = { announced.append($0) }

        process.transition(.failed)
        XCTAssertEqual(announced, [], "A stop with no reported failure restarts by itself")
        process.transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(announced, [], "Sign-in has its own notice")
        process.transition(.failed, failure: .recoveryFailed)
        XCTAssertEqual(announced, [agent.id])
        process.transition(.failed, failure: .recoveryFailed)
        XCTAssertEqual(announced, [agent.id], "The same pause is announced once")
        process.transition(.ready)
        process.transition(.failed, failure: .missingSession("session"))
        XCTAssertEqual(announced, [agent.id, agent.id])
    }
}
