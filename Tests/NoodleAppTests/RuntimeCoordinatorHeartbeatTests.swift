// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleRuntime

@MainActor final class RuntimeCoordinatorHeartbeatTests: XCTestCase {
    private func fixture() throws -> RuntimeCoordinatorFixture {
        let f = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        return f
    }

    func testHeartbeatWaitsForDeadlineAndNeverCatchesUpInABurst() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.canReceiveHeartbeat = true
        f.runtime.configureHeartbeats(intervalMinutes: 1)
        let initial = f.clock.date
        f.runtime.seedHeartbeatActivity(for: agent.id, at: initial)
        f.clock.date = initial.addingTimeInterval(59)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0)
        f.clock.date = initial.addingTimeInterval(60)
        f.runtime.checkHeartbeats()
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 1)
        f.clock.date = initial.addingTimeInterval(86_400)
        f.runtime.checkHeartbeats()
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 2)
    }

    /// Every app counts a bot's first heartbeat from the last message in any of its conversations, else from when it was made.
    func testHeartbeatsCountFromTheLastMessageInABotsConversations() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.canReceiveHeartbeat = true
        f.runtime.configureHeartbeats(intervalMinutes: 1)
        let conversations = try f.repository.loadConversations().filter { $0.participantIDs.contains(agent.id) }
        XCTAssertFalse(conversations.isEmpty)
        let said = f.clock.date.addingTimeInterval(-30)
        f.runtime.seedHeartbeatActivity(for: [agent], conversations: conversations) { id in
            conversations.contains { $0.id == id } ? said : nil
        }
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0, "Half an interval since it last spoke")
        f.clock.date.addTimeInterval(30)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 1)
    }

    func testOverdueBusyBotsKeepTheirHeartbeatUntilTheyCanReceiveIt() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        f.runtime.configureHeartbeats(intervalMinutes: 1)
        f.runtime.seedHeartbeatActivity(for: agent.id, at: f.clock.date.addingTimeInterval(-600))
        process.transition(.working)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0)
        XCTAssertNil(f.runtime.lastActiveDates[agent.id])
        // A runtime may become ready without reporting a completed work transition.
        process.canReceiveHeartbeat = true
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 1)
    }

    func testFinishingRealWorkAndNewMessagesRestartTheInactivityCountdown() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.canReceiveHeartbeat = true
        f.runtime.configureHeartbeats(intervalMinutes: 1)
        f.runtime.seedHeartbeatActivity(for: agent.id, at: f.clock.date.addingTimeInterval(-600))
        process.transition(.working)
        process.transition(.ready)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0)
        f.clock.date.addTimeInterval(59)
        f.runtime.recordActivity(for: agent.id)
        f.clock.date.addTimeInterval(59)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0)
        f.clock.date.addTimeInterval(1)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 1)
    }

    func testBotIsLastActiveWhenItsTurnEnds() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.transition(.working)
        f.clock.date.addTimeInterval(90)
        process.transition(.ready)
        let finished = f.clock.date
        f.clock.date.addTimeInterval(600)
        f.runtime.recordActivity(for: agent.id)
        f.runtime.configureHeartbeats(intervalMinutes: 5)
        XCTAssertEqual(f.runtime.lastActiveDates[agent.id], finished)
    }

    func testBotIsLastActiveWhenARestartCutsItsTurnShort() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.transition(.working)
        f.clock.date.addTimeInterval(90)
        let cut = f.clock.date
        f.runtime.restart(agent: agent, repository: f.repository)
        f.clock.date.addTimeInterval(600)
        XCTAssertEqual(f.runtime.lastActiveDates[agent.id], cut)
    }

    func testScheduledWakeFiresOnceWhenDueAndTheBotIsFree() async throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        let start = f.clock.date
        _ = try f.repository.scheduleWake(agentID: agent.id, at: start.addingTimeInterval(600), note: "Check the build", now: start)
        f.runtime.refreshWakes(for: agent.id, repository: f.repository)
        await f.runtime.settleWakes()
        process.canReceiveHeartbeat = true
        f.clock.date = start.addingTimeInterval(599)
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 0)
        f.clock.date = start.addingTimeInterval(700)
        process.canReceiveHeartbeat = false
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 0, "A busy bot keeps its wake until it is free")
        process.canReceiveHeartbeat = true
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 1)
        XCTAssertEqual(process.heartbeats, 0)
        XCTAssertEqual(try f.repository.listWakes(agentID: agent.id).due.map(\.note), ["Check the build"])
    }

    func testOverdueRecurringWakeSurvivesAnUnreadableSchedule() async throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        let wake = try f.repository.scheduleWake(agentID: agent.id, every: "0 * * * *", note: "Check the build", now: f.clock.date)
        f.runtime.refreshWakes(for: agent.id, repository: f.repository)
        await f.runtime.settleWakes()
        let file = f.repository.storage(for: agent.id).package.appendingPathComponent("wakes.json")
        let saved = try Data(contentsOf: file)
        let unreadable = Data("incomplete schedule".utf8)
        try unreadable.write(to: file, options: .atomic)
        process.canReceiveHeartbeat = true
        f.clock.date = wake.dueAt
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 0)
        XCTAssertEqual(try Data(contentsOf: file), unreadable)

        try saved.write(to: file, options: .atomic)
        f.clock.date += 60
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 1)
        let list = try f.repository.listWakes(agentID: agent.id)
        XCTAssertEqual(list.due.map(\.id), [wake.id])
        XCTAssertEqual(list.pending.map(\.id), [wake.id])
        let next = try XCTUnwrap(list.pending.first?.dueAt)
        XCTAssertGreaterThan(next, f.clock.date)
        f.clock.date = next
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 2)
    }

    func testStartingWithAnUnreadableScheduleRetriesWithoutAnotherRefresh() async throws {
        let f = try fixture(), agent = try f.agent()
        let wake = try f.repository.scheduleWake(agentID: agent.id, every: "0 * * * *", note: "Check again", now: f.clock.date)
        let file = f.repository.storage(for: agent.id).package.appendingPathComponent("wakes.json")
        let saved = try Data(contentsOf: file)
        try Data("temporarily unreadable".utf8).write(to: file, options: .atomic)
        f.clock.date = wake.dueAt
        let process = try f.start(agent)
        await f.runtime.settleWakes()
        process.canReceiveHeartbeat = true
        XCTAssertEqual(process.wakes, 0)
        try saved.write(to: file, options: .atomic)

        f.clock.date += 60
        for _ in 0..<2 {
            f.runtime.checkWakes(repository: f.repository)
            await f.runtime.settleWakes()
        }
        XCTAssertEqual(process.wakes, 1)
        let listed = try f.repository.listWakes(agentID: agent.id)
        XCTAssertEqual(listed.due, [wake])
        XCTAssertEqual(listed.pending.map(\.id), [wake.id])
        XCTAssertGreaterThan(try XCTUnwrap(listed.pending.first?.dueAt), f.clock.date)
    }

    func testStartupRetryFindsAnUnreadNoteWithoutAPendingDeadline() async throws {
        let f = try fixture(), agent = try f.agent()
        try f.repository.deliverWake(agentID: agent.id, note: "Still unread", at: f.clock.date)
        let file = f.repository.storage(for: agent.id).package.appendingPathComponent("wakes.json")
        let saved = try Data(contentsOf: file)
        try Data("incomplete".utf8).write(to: file, options: .atomic)
        let process = try f.start(agent)
        await f.runtime.settleWakes()
        process.canReceiveHeartbeat = true
        f.clock.date += 60
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 0)

        try saved.write(to: file, options: .atomic)
        f.clock.date += 60
        for _ in 0..<3 {
            f.runtime.checkWakes(repository: f.repository)
            await f.runtime.settleWakes()
        }
        XCTAssertEqual(process.wakes, 1)
        XCTAssertEqual(try f.repository.listWakes(agentID: agent.id).due.map(\.note), ["Still unread"])
    }

    func testRetryAfterStorageFailureHonoursCancellationAndTheNextDeadline() async throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        let start = f.clock.date
        let withdrawn = try f.repository.scheduleWake(agentID: agent.id, at: start + 300, note: "Withdraw", now: start)
        let later = try f.repository.scheduleWake(agentID: agent.id, at: start + 900, note: "Keep", now: start)
        f.runtime.refreshWakes(for: agent.id, repository: f.repository)
        await f.runtime.settleWakes()
        let file = f.repository.storage(for: agent.id).package.appendingPathComponent("wakes.json")
        let saved = try Data(contentsOf: file)
        try Data("unreadable".utf8).write(to: file, options: .atomic)
        process.canReceiveHeartbeat = true
        f.clock.date = withdrawn.dueAt
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        try saved.write(to: file, options: .atomic)
        _ = try f.repository.cancelWake(agentID: agent.id, id: withdrawn.id)
        f.clock.date += 60
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 0)
        f.clock.date = later.dueAt
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 1)
        XCTAssertEqual(try f.repository.listWakes(agentID: agent.id).due.map(\.id), [later.id])
    }

    func testStartingWithAFiredUnreadWakeNotifiesOnceAndKeepsTheNextWakeScheduled() async throws {
        let f = try fixture(), agent = try f.agent()
        let start = f.clock.date
        let first = try f.repository.scheduleWake(agentID: agent.id, at: start.addingTimeInterval(300), note: "Check the build", now: start)
        let later = try f.repository.scheduleWake(agentID: agent.id, at: start.addingTimeInterval(900), note: "Check deployment", now: start)
        f.clock.date = first.dueAt
        // The previous host saved the fired wake and exited before the bot read it.
        XCTAssertTrue(try f.repository.takeDueWakes(agentID: agent.id, at: f.clock.date))
        let process = try f.start(agent)
        await f.runtime.settleWakes()
        process.canReceiveHeartbeat = false
        f.runtime.checkWakes(repository: f.repository)
        XCTAssertEqual(process.wakes, 0)
        process.canReceiveHeartbeat = true
        f.runtime.checkWakes(repository: f.repository)
        f.runtime.refreshWakes(for: agent.id, repository: f.repository)
        await f.runtime.settleWakes()
        f.runtime.checkWakes(repository: f.repository)
        XCTAssertEqual(process.wakes, 1)
        let listed = try f.repository.listWakes(agentID: agent.id)
        XCTAssertEqual(listed.due, [first])
        XCTAssertEqual(listed.pending, [later])

        f.runtime.stop(agentID: agent.id, revokeAccess: false)
        let restarted = try f.start(agent)
        await f.runtime.settleWakes()
        restarted.canReceiveHeartbeat = true
        f.runtime.checkWakes(repository: f.repository)
        XCTAssertEqual(restarted.wakes, 0)
        f.clock.date = later.dueAt
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(restarted.wakes, 1)
        XCTAssertEqual(try f.repository.listWakes(agentID: agent.id).due, [later])
    }

    func testUnreadAndOverdueWakesOnStartupReachTheBotTogether() async throws {
        let f = try fixture(), agent = try f.agent()
        let start = f.clock.date
        try f.repository.deliverWake(agentID: agent.id, note: "Follow up", at: start)
        let wake = try f.repository.scheduleWake(agentID: agent.id, at: start.addingTimeInterval(300), note: "Check the build", now: start)
        f.clock.date = wake.dueAt
        let process = try f.start(agent)
        await f.runtime.settleWakes()
        process.canReceiveHeartbeat = true
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        f.runtime.checkWakes(repository: f.repository)
        XCTAssertEqual(process.wakes, 1)
        XCTAssertEqual(try f.repository.listWakes(agentID: agent.id).due.map(\.note), ["Follow up", "Check the build"])
    }

    func testFailedNoticeDoesNotDisarmAnExistingWake() async throws {
        let f = try fixture(), agent = try f.agent()
        let start = f.clock.date
        let withdrawn = try f.repository.scheduleWake(agentID: agent.id, at: start + 300, note: "Withdraw", now: start)
        let kept = try f.repository.scheduleWake(agentID: agent.id, at: start + 310, note: "Check the build", now: start)
        let process = try f.start(agent)
        await f.runtime.settleWakes()
        process.canReceiveHeartbeat = true

        let file = f.repository.storage(for: agent.id).package.appendingPathComponent("wakes.json")
        let saved = try Data(contentsOf: file)
        let unreadable = Data("temporarily unreadable".utf8)
        try unreadable.write(to: file, options: .atomic)
        f.clock.date = withdrawn.dueAt - 1
        f.runtime.wake(agent.id, note: "Skills changed", repository: f.repository)
        await f.runtime.settleWakes()
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 0)
        XCTAssertEqual(try Data(contentsOf: file), unreadable)

        try saved.write(to: file, options: .atomic)
        _ = try f.repository.cancelWake(agentID: agent.id, id: withdrawn.id)
        f.clock.date = withdrawn.dueAt
        f.runtime.checkWakes(repository: f.repository)
        await f.runtime.settleWakes()
        XCTAssertEqual(process.wakes, 0)
        f.clock.date = kept.dueAt
        for _ in 0..<2 {
            f.runtime.checkWakes(repository: f.repository)
            await f.runtime.settleWakes()
        }
        XCTAssertEqual(process.wakes, 1)
        XCTAssertEqual(try f.repository.listWakes(agentID: agent.id).due, [kept])
    }

    func testToolChangesRefreshTheIndexAndLeaveOneReminderForABusyBot() async throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        let workspace = f.repository.directory(for: agent)
        let broker = ToolBridgeBroker(registry: ToolProviderRegistry()) { _ in .none }
        f.runtime.observeToolSkills(of: broker, repository: f.repository) { $0 == agent.id ? agent : nil }
        let skills = ["case", "vision"]
        ToolProviderSkills.synchronize(workspace: workspace, providers: skills.map {
            (ToolProviderManifest(id: $0, title: $0, summary: "Fixture."), [])
        })
        broker.onSkillsChanged?(agent.id, skills)
        try await f.clock.waitUntil { (try? f.repository.readWakeSchedule(agentID: agent.id).hasUnread) == true }
        await f.runtime.settleWakes()
        let index = try String(contentsOf: workspace.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        let notes = try f.repository.listWakes(agentID: agent.id).due.map(\.note)
        XCTAssertEqual(notes.count, 1)
        let note = try XCTUnwrap(notes.first)
        for skill in skills {
            let path = ".agents/skills/\(skill)/SKILL.md"
            XCTAssertTrue(index.contains(path))
            XCTAssertTrue(note.contains(path))
        }
        XCTAssertEqual(process.wakes, 0)
        process.canReceiveHeartbeat = true
        f.runtime.checkWakes(repository: f.repository)
        XCTAssertEqual(process.wakes, 1)
    }

    func testANoteFromNoodleWakesTheBotOnceItIsFree() async throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.canReceiveHeartbeat = false
        f.runtime.wake(agent.id, note: "Build box is unused", repository: f.repository)
        await f.runtime.settleWakes()
        f.runtime.checkWakes(repository: f.repository)
        XCTAssertEqual(process.wakes, 0, "A busy bot gets the note when it is free")
        process.canReceiveHeartbeat = true
        f.runtime.checkWakes(repository: f.repository)
        XCTAssertEqual(process.wakes, 1)
        XCTAssertEqual(try f.repository.listWakes(agentID: agent.id).due.map(\.note), ["Build box is unused"])
    }

    func testOrganizeOnlyReachesAnIdleBot() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        XCTAssertFalse(f.runtime.canOrganize(agent.id))
        f.runtime.organize(agent.id)
        XCTAssertEqual(process.organizes, 0, "A busy bot is never interrupted")
        process.canReceiveHeartbeat = true
        XCTAssertTrue(f.runtime.canOrganize(agent.id))
        f.runtime.organize(agent.id)
        XCTAssertEqual(process.organizes, 1)
        XCTAssertEqual(process.heartbeats, 0)
    }

    func testPerBotSettingsDoNotResetOtherBotsAndReenableStartsFreshCountdown() throws {
        let f = try fixture(), a = try f.agent("A"), b = try f.agent("B")
        let first = try f.start(a), second = try f.start(b)
        first.canReceiveHeartbeat = true; second.canReceiveHeartbeat = true
        f.runtime.configureHeartbeats(intervalMinutes: 1)
        f.runtime.seedHeartbeatActivity(for: a.id, at: f.clock.date)
        f.runtime.seedHeartbeatActivity(for: b.id, at: f.clock.date)
        f.clock.date.addTimeInterval(30)
        f.runtime.setHeartbeatEnabled(false, for: a.id, repository: f.repository)
        f.clock.date.addTimeInterval(30)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(first.heartbeats, 0)
        XCTAssertEqual(second.heartbeats, 1)
        f.runtime.setHeartbeatEnabled(true, for: a.id, repository: f.repository)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(first.heartbeats, 0)
        f.clock.date.addTimeInterval(60)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(first.heartbeats, 1)
        XCTAssertEqual(second.heartbeats, 2)
    }

    func testGlobalDisableAndIntervalChangeRebaseAllTrackedBots() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.canReceiveHeartbeat = true
        f.runtime.seedHeartbeatActivity(for: agent.id, at: f.clock.date)
        f.runtime.configureHeartbeats(enabled: false, intervalMinutes: 1)
        f.clock.date.addTimeInterval(600)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0)
        f.runtime.configureHeartbeats(enabled: true)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0)
        f.clock.date.addTimeInterval(30)
        f.runtime.configureHeartbeats(intervalMinutes: 2)
        f.clock.date.addTimeInterval(119)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 0)
        f.clock.date.addTimeInterval(1)
        f.runtime.checkHeartbeats()
        XCTAssertEqual(process.heartbeats, 1)
        XCTAssertEqual(AgentHeartbeatConfiguration.load(from: f.defaults), f.runtime.heartbeatConfiguration)
    }

    func testRelaunchKeepsPersistedActivityAndLastActiveButRemovalClearsThem() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.canReceiveHeartbeat = true
        f.runtime.configureHeartbeats(intervalMinutes: 1)
        f.runtime.seedHeartbeatActivity(for: agent.id, at: f.clock.date.addingTimeInterval(-60))
        f.runtime.checkHeartbeats()
        process.transition(.working)
        process.transition(.ready)
        let last = f.clock.date
        f.runtime.stopAll()
        let reloaded = AgentRuntimeCoordinator(discovery: f.discovery, defaults: f.defaults,
            makeProcess: { f.factory.make($0) }, sleep: { try await f.clock.sleep($0) }, now: { f.clock.date })
        defer { reloaded.stopAll() }
        XCTAssertEqual(reloaded.lastActiveDates[agent.id], last)
        XCTAssertEqual(reloaded.heartbeatConfiguration.intervalMinutes, 1)
        reloaded.seedHeartbeatActivity(for: agent.id, at: last.addingTimeInterval(-600))
        reloaded.start(agent: agent, repository: f.repository)
        let next = try XCTUnwrap(f.factory.processes.last)
        next.canReceiveHeartbeat = true
        reloaded.checkHeartbeats()
        XCTAssertEqual(next.heartbeats, 0, "Reseeding must not replace persisted activity")
        f.clock.date.addTimeInterval(60)
        reloaded.checkHeartbeats()
        XCTAssertEqual(next.heartbeats, 1)
        reloaded.stop(agentID: agent.id)
        XCTAssertNil(reloaded.lastActiveDates[agent.id])
        XCTAssertNil(f.defaults.dictionary(forKey: "Noodle.heartbeat.lastDates")?[agent.id.uuidString])
        XCTAssertNil(f.defaults.dictionary(forKey: "Noodle.heartbeat.lastActivityDates")?[agent.id.uuidString])
    }

    func testMalformedSavedDatesAreIgnored() throws {
        let f = try fixture(), agent = try f.agent()
        for key in ["Noodle.heartbeat.lastDates", "Noodle.heartbeat.lastActivityDates"] {
            f.defaults.set(["invalid UUID": 10, agent.id.uuidString: "not a date"], forKey: key)
        }
        let runtime = AgentRuntimeCoordinator(discovery: f.discovery, defaults: f.defaults)
        XCTAssertTrue(runtime.lastActiveDates.isEmpty)
    }
}
