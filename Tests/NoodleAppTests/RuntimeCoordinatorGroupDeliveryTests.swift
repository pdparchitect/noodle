// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import NoodleCore
@testable import NoodleRuntime

@MainActor final class RuntimeCoordinatorGroupDeliveryTests: XCTestCase {
    private func fixture() throws -> RuntimeCoordinatorFixture {
        let f = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        return f
    }

    private func group(_ agents: [AgentRecord], lead: AgentRecord) -> BotConversation {
        BotConversation(displayName: "Team", kind: .group, participantIDs: agents.map(\.id), leadID: lead.id)
    }

    func testMentionWakesMemberOnceAndOnlyInterruptsNamedMember() async throws {
        let f = try fixture()
        let lead = try f.agent("Lead"), reviewer = try f.agent("Reviewer"), other = try f.agent("Other")
        let members = [lead, reviewer, other], team = group(members, lead: lead)
        let leader = try f.start(lead), named = try f.start(reviewer), remaining = try f.start(other)
        leader.transition(.working)
        named.transition(.working)
        f.runtime.notify(members, in: team, body: "Review", repository: f.repository)
        let firstHold = try await f.clock.next(GroupLead.headStart)
        let start = f.clock.waits.count
        f.runtime.notify([lead, reviewer], in: team, body: "@Reviewer please stop", repository: f.repository, interrupt: true)
        XCTAssertEqual(leader.notifications.count, 2)
        XCTAssertEqual(named.notifications.count, 1)
        XCTAssertEqual(leader.cancels, 0)
        XCTAssertEqual(named.cancels, 1)
        XCTAssertEqual(remaining.notifications.count, 0)
        firstHold.resolve(.success(()))
        try await f.clock.waitUntil { remaining.notifications.count == 1 }
        XCTAssertEqual(named.notifications.count, 1)
        XCTAssertFalse(f.clock.waits.dropFirst(start).contains { $0.0 == GroupLead.headStart })
    }

    func testRefreshDropsDelayedWakeForBotRemovedFromRoster() async throws {
        let f = try fixture()
        let lead = try f.agent("Lead"), removed = try f.agent("Removed"), other = try f.agent("Other")
        let members = [lead, removed, other]
        _ = try f.start(lead)
        let stopped = try f.start(removed), remaining = try f.start(other)
        f.runtime.notify(members, in: group(members, lead: lead), body: "Review", repository: f.repository)
        let hold = try await f.clock.next(GroupLead.headStart)
        f.runtime.refresh(agents: [lead, other], repository: f.repository)
        XCTAssertEqual(stopped.stops, 1)
        hold.resolve(.success(()))
        try await f.clock.waitUntil { remaining.notifications.count == 1 }
        XCTAssertNil(f.runtime.snapshots[removed.id])
        XCTAssertEqual(f.factory.processes.filter { $0.configuration.id == removed.id }.count, 1)
    }
}
