// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleRuntime
import XCTest
@testable import Noodle

/// A bot suspended on this Mac stays listed but takes no new turn until its time runs out or it is unsuspended.
@MainActor final class BotSuspensionTests: XCTestCase {
    private func fixture() throws -> StoreFixture {
        let f = try StoreFixture()
        addTeardownBlock { await MainActor.run { f.cleanUp() } }
        return f
    }

    private func processes(_ f: StoreFixture) -> [RuntimeProcessFixture] {
        f.runtime.factory.processes.filter { $0.configuration.id == f.a.id }
    }

    func testASuspendedBotFinishesItsTurnStaysListedAndContinuesWhenUnsuspended() throws {
        let f = try fixture()
        f.store.startAgents()
        let turn = try XCTUnwrap(processes(f).last)
        turn.transition(.working)

        f.store.setSuspended(until: Date().addingTimeInterval(3600), agentID: f.a.id)
        XCTAssertEqual(turn.stops, 0, "The turn under way goes on")
        turn.transition(.ready)
        XCTAssertEqual(turn.stops, 1)
        let held = f.runtime.runtime.snapshot(for: f.a.id)
        XCTAssertEqual(held.phase, .offline, "Shown stopped, so its picture is gray")
        XCTAssertTrue(held.detail.hasPrefix("Suspended until"), held.detail)

        // Still listed, saying until when, and kept in agent.json.
        XCTAssertTrue(f.store.conversations.contains { $0.id == f.directA.id })
        XCTAssertTrue(f.store.pauseSummary(for: f.directA)?.hasPrefix("Suspended until") == true)
        XCTAssertNotNil(try f.repository.loadAgents().first { $0.id == f.a.id }?.suspendedUntil)
        f.runtime.runtime.reconcile(agents: f.store.agents, repository: f.repository, immediately: true)
        XCTAssertEqual(processes(f).count, 1, "No new turn starts while it is suspended")

        f.store.setSuspended(until: nil, agentID: f.a.id)
        XCTAssertNil(f.runtime.runtime.heldAgents[f.a.id])
        XCTAssertEqual(processes(f).count, 2)
        XCTAssertNil(f.store.pauseSummary(for: f.directA))
    }

    func testAGroupRowLeavesOutASuspendedBotButNamesOneThatWaits() throws {
        let f = try fixture()
        let group = try f.group()
        f.store.setSuspended(until: Date().addingTimeInterval(3600), agentID: f.a.id)

        XCTAssertNil(f.store.sidebarPause(for: group)?.summary, "Suspending it was deliberate")
        XCTAssertEqual(f.store.pauseSummary(for: group), "Paused: Ada", "Over the conversation it is still named")
        XCTAssertTrue(f.store.sidebarPause(for: f.directA)?.summary.hasPrefix("Suspended until") == true, "Its own row says so")

        let grace = try f.runtime.start(f.b)
        grace.transition(.failed, failure: .recoveryFailed)
        XCTAssertEqual(f.store.sidebarPause(for: group)?.summary, "Paused: Grace")
    }

    func testASuspensionSavedEarlierHoldsTheBotWhenNoodleOpensUntilItRunsOut() throws {
        let f = try fixture()
        try f.repository.setAgentSuspended(until: AgentRecord.indefinitely, agentID: f.a.id)
        try f.repository.setAgentSuspended(until: Date().addingTimeInterval(-1), agentID: f.b.id)
        f.store.reload()
        f.store.startAgents()
        XCTAssertEqual(f.runtime.runtime.heldAgents[f.a.id], "Suspended")
        XCTAssertTrue(processes(f).isEmpty, "A suspended bot does not start")
        XCTAssertNil(f.runtime.runtime.heldAgents[f.b.id], "A suspension that ran out no longer holds")
        XCTAssertFalse(f.runtime.factory.processes.filter { $0.configuration.id == f.b.id }.isEmpty)
    }

    /// Unsuspending a bot that also used up its spending budget leaves it held by the budget.
    func testUnsuspendingLeavesTheBudgetHold() throws {
        let f = try fixture()
        f.store.startAgents()
        f.store.setSuspended(until: AgentRecord.indefinitely, agentID: f.a.id)
        f.store.setBudget(TokenLimit(tokens: 10, length: 1, unit: .days), for: f.a)
        f.runtime.runtime.onUsage?(UsageSample(date: Date(), agentID: f.a.id, agentName: "Ada", harness: "codex",
                                               model: "gpt-5", tokens: UsageTokens(input: 50), costUSD: nil))
        XCTAssertEqual(f.runtime.runtime.heldAgents[f.a.id], "Suspended", "The suspension says so first")
        f.store.setSuspended(until: nil, agentID: f.a.id)
        XCTAssertTrue(f.runtime.runtime.heldAgents[f.a.id]?.hasPrefix("Spending budget reached.") == true)
    }

    /// Hidden, suspended conversations wait at the end of the sidebar: a pinned one keeps its pin, one suspended until a
    /// time stays where it is, and a new message brings one back, also in a muted group.
    func testHidingSuspendedBotsMovesThemToTheirOwnSectionUntilAMessageArrives() throws {
        let f = try fixture(), group = try f.group([f.a.id, f.b.id])
        func sections() -> NoodleStore.SidebarSections { f.store.sidebarSections(.standard, hidesSuspended: true) }
        f.store.setPinned(true, conversationID: f.directA.id)
        f.store.setSuspended(until: AgentRecord.indefinitely, agentID: f.a.id)
        f.store.setSuspended(until: Date().addingTimeInterval(3600), agentID: f.b.id)

        XCTAssertEqual(sections().suspended.map(\.id), [f.directA.id], "Only the one that waits for someone")
        XCTAssertTrue(sections().pinned.isEmpty)
        XCTAssertEqual(sections().bots.map(\.id), [f.directB.id])
        XCTAssertEqual(sections().groups.map(\.id), [group.id], "One of its bots comes back by itself")
        XCTAssertTrue(f.store.isPinned(f.directA.id))
        XCTAssertTrue(f.store.sidebarSections(.standard).suspended.isEmpty, "Off, nothing moves")
        XCTAssertEqual(f.store.sidebarSections(.standard).pinned.compactMap { $0.conversation?.id }, [f.directA.id])

        f.store.setSuspended(until: AgentRecord.indefinitely, agentID: f.b.id)
        XCTAssertEqual(Set(sections().suspended.map(\.id)), [f.directA.id, f.directB.id, group.id])

        f.store.setMuted(true, conversationID: group.id)
        for conversation in [group, f.directA] {
            try f.repository.append(ChatMessage(conversationID: conversation.id, author: .agent(f.a.id), body: "Done",
                                                createdAt: Date().addingTimeInterval(10), delivery: .delivered))
        }
        f.store.refreshTranscripts()
        XCTAssertEqual(sections().suspended.map(\.id), [f.directB.id])
        XCTAssertEqual(sections().pinned.compactMap { $0.conversation?.id }, [f.directA.id])
        XCTAssertEqual(sections().groups.map(\.id), [group.id])
    }

    /// Suspend All Bots in Group suspends each bot in it this Mac may suspend for the time chosen, leaving out an
    /// archived bot, one another device runs and one already suspended until someone unsuspends it. The group stays.
    func testSuspendingAllBotsInAGroupSuspendsEachForTheTimeChosenAndUnsuspendingBringsThemBack() throws {
        let f = try fixture()
        let archived = try f.runtime.agent("Linus")
        let waiting = try f.runtime.agent("Hopper")
        let elsewhere = try f.runtime.agent("Remote")
        f.store.reload()
        let group = try f.group([f.a.id, f.b.id, archived.id, waiting.id, elsewhere.id])
        f.store.setArchived(true, agentID: archived.id)
        f.store.setSuspended(until: AgentRecord.indefinitely, agentID: waiting.id)
        f.runtime.runtime.remoteAgentIDs = [elsewhere.id]
        func record(_ id: UUID) -> AgentRecord? { f.store.agents.first { $0.id == id } }

        XCTAssertTrue(f.store.canSuspendBots(in: group))
        XCTAssertFalse(f.store.allBotsSuspended(in: group), "Ada and Grace are not suspended yet")
        XCTAssertFalse(f.store.canSuspendBots(in: f.directA), "Only a group offers it")

        let until = Date().addingTimeInterval(4 * 3600)
        f.store.setSuspended(until: until, allBotsIn: group)
        for bot in [f.a, f.b] {
            let suspended = try XCTUnwrap(record(bot.id)?.suspendedUntil, bot.displayName)
            XCTAssertEqual(suspended.timeIntervalSince1970, until.timeIntervalSince1970, accuracy: 1, bot.displayName)
            XCTAssertTrue(f.runtime.runtime.heldAgents[bot.id]?.hasPrefix("Suspended until") == true, "Held everywhere it talks")
        }
        XCTAssertEqual(record(waiting.id)?.isSuspendedIndefinitely, true, "Not cut short to the time chosen")
        XCTAssertNil(record(archived.id)?.suspendedUntil, "An archived bot is left as it is")
        XCTAssertNil(record(elsewhere.id)?.suspendedUntil, "One this Mac cannot suspend is left out")
        XCTAssertTrue(f.store.conversations.contains { $0.id == group.id && $0.archivedAt == nil }, "The group stays")
        XCTAssertTrue(f.store.allBotsSuspended(in: group), "So it offers Unsuspend All Bots in Group")

        f.store.setSuspended(until: nil, allBotsIn: group)
        for bot in [f.a, f.b, waiting] {
            XCTAssertEqual(record(bot.id)?.isSuspended(), false, bot.displayName)
            XCTAssertNil(f.runtime.runtime.heldAgents[bot.id], bot.displayName)
        }
        XCTAssertNil(record(elsewhere.id)?.suspendedUntil)
        XCTAssertFalse(f.store.allBotsSuspended(in: group))
    }

    /// A group with no bot this Mac may suspend offers neither Suspend nor Unsuspend All Bots in Group.
    func testAGroupWithNoBotThisMacMaySuspendOffersNoSuspension() throws {
        let f = try fixture()
        let group = try f.group()
        f.store.setArchived(true, agentID: f.a.id)
        f.runtime.runtime.remoteAgentIDs = [f.b.id]
        XCTAssertFalse(f.store.canSuspendBots(in: group))
        XCTAssertFalse(f.store.allBotsSuspended(in: group))
    }

    /// The launcher drops a bot suspended until someone unsuspends it, and a group whose bots all are; a bot suspended
    /// until a time, and a group with one bot still free, stay.
    func testTheLauncherLeavesOutBotsAndGroupsSuspendedUntilUnsuspended() throws {
        let f = try fixture()
        let group = try f.group()
        func shown() -> Set<UUID> { Set(AgentPickerItem.items(in: f.store, floating: []).map(\.id)) }

        f.store.setSuspended(until: Date().addingTimeInterval(3600), agentID: f.a.id)
        XCTAssertEqual(shown(), [f.directA.id, f.directB.id, group.id], "A suspension that runs out keeps them")

        f.store.setSuspended(until: AgentRecord.indefinitely, agentID: f.a.id)
        XCTAssertEqual(shown(), [f.directB.id, group.id], "Grace is still free in the group")

        f.store.setSuspended(until: AgentRecord.indefinitely, agentID: f.b.id)
        XCTAssertEqual(shown(), [])
    }
}
