// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class AgentHeartbeatTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let bob = UUID()
    private let builder = UUID()

    func testDefaultsAreEnabledAndThirtyMinutes() {
        let configuration = AgentHeartbeatConfiguration()
        XCTAssertTrue(configuration.isEnabled)
        XCTAssertTrue(configuration.isEnabled(for: bob))
        XCTAssertEqual(configuration.interval, 1_800)
    }

    func testNoHeartbeatBeforeDeadlineAndOneAtThirtyMinutes() {
        var scheduler = tracked()
        XCTAssertEqual(due(&scheduler, after: 1_799), [])
        XCTAssertEqual(due(&scheduler, after: 1_800), [bob])
        XCTAssertEqual(due(&scheduler, after: 1_800), [])
        XCTAssertEqual(due(&scheduler, after: 1_801), [])
        XCTAssertEqual(due(&scheduler, after: 3_600), [bob])
    }

    func testIncomingOrOutgoingActivityResetsTheWholeInterval() {
        var scheduler = tracked()
        scheduler.recordActivity(for: bob, at: start.addingTimeInterval(1_700))
        XCTAssertEqual(due(&scheduler, after: 1_800), [])
        scheduler.recordActivity(for: bob, at: start.addingTimeInterval(2_000))
        XCTAssertEqual(due(&scheduler, after: 3_799), [])
        XCTAssertEqual(due(&scheduler, after: 3_800), [bob])
    }

    func testPollingDoesNotResetInactivity() {
        var scheduler = tracked()
        for second in 1..<1_800 { XCTAssertEqual(due(&scheduler, after: Double(second)), []) }
        XCTAssertEqual(due(&scheduler, after: 1_800), [bob])
    }

    func testAgentsHaveIndependentTimers() {
        var scheduler = tracked()
        scheduler.recordActivity(for: builder, at: start.addingTimeInterval(900))
        let both: Set<UUID> = [bob, builder]
        XCTAssertEqual(scheduler.takeDueHeartbeats(readyAgentIDs: both, at: start.addingTimeInterval(1_800)), [bob])
        XCTAssertEqual(scheduler.takeDueHeartbeats(readyAgentIDs: both, at: start.addingTimeInterval(2_700)), [builder])
    }

    func testBusyStartingOfflineAndFailedAgentsAreNotEligible() {
        var scheduler = tracked()
        XCTAssertEqual(scheduler.takeDueHeartbeats(readyAgentIDs: [], at: start.addingTimeInterval(3_600)), [])
        // Completing work is itself activity; don't immediately wake the newly idle agent.
        scheduler.recordActivity(for: bob, at: start.addingTimeInterval(3_600))
        XCTAssertEqual(due(&scheduler, after: 3_601), [])
        XCTAssertEqual(due(&scheduler, after: 5_400), [bob])
    }

    func testLongSleepProducesOneHeartbeatNotCatchUpTurns() {
        var scheduler = tracked()
        XCTAssertEqual(due(&scheduler, after: 86_400), [bob])
        XCTAssertEqual(due(&scheduler, after: 86_401), [])
        XCTAssertEqual(due(&scheduler, after: 88_200), [bob])
    }

    func testPersistedActivitySurvivesSchedulerRecreation() {
        var scheduler = AgentHeartbeatScheduler(lastActivity: [bob: start])
        XCTAssertEqual(due(&scheduler, after: 1_799), [])
        XCTAssertEqual(due(&scheduler, after: 1_800), [bob])
    }

    func testRegisteringAStartedRuntimeDoesNotResetPersistedIdleness() {
        var scheduler = AgentHeartbeatScheduler(lastActivity: [bob: start])
        XCTAssertFalse(scheduler.register(bob, at: start.addingTimeInterval(1_700)))
        XCTAssertEqual(due(&scheduler, after: 1_800), [bob])
    }

    func testNewBotIsTrackedFromItsKnownActivityDate() {
        var scheduler = AgentHeartbeatScheduler()
        XCTAssertTrue(scheduler.register(bob, at: start))
        XCTAssertFalse(scheduler.register(bob, at: start.addingTimeInterval(900)))
        XCTAssertEqual(due(&scheduler, after: 1_800), [bob])
    }

    func testDisabledByDefaultOverrideAndReenableStartsFresh() {
        var scheduler = tracked()
        scheduler.configure(.init(isEnabled: false), at: start.addingTimeInterval(500))
        XCTAssertEqual(due(&scheduler, after: 9_000), [])
        scheduler.configure(.init(), at: start.addingTimeInterval(9_000))
        XCTAssertEqual(due(&scheduler, after: 9_001), [])
        XCTAssertEqual(due(&scheduler, after: 10_800), [bob])
    }

    func testPerBotOptOutDoesNotDisableOtherBots() {
        var scheduler = tracked()
        scheduler.recordActivity(for: builder, at: start)
        scheduler.configure(.init(disabledAgentIDs: [bob]), at: start)
        XCTAssertEqual(scheduler.takeDueHeartbeats(readyAgentIDs: [bob, builder], at: start.addingTimeInterval(1_800)), [builder])
        scheduler.configure(.init(), at: start.addingTimeInterval(2_000))
        XCTAssertEqual(due(&scheduler, after: 2_001), [])
        XCTAssertEqual(due(&scheduler, after: 3_800), [bob])
    }

    func testChangingIntervalStartsFreshAndUnchangedSettingsDoNotReset() {
        var scheduler = tracked()
        scheduler.configure(.init(intervalMinutes: 5), at: start.addingTimeInterval(100))
        scheduler.configure(.init(intervalMinutes: 5), at: start.addingTimeInterval(200))
        XCTAssertEqual(due(&scheduler, after: 399), [])
        XCTAssertEqual(due(&scheduler, after: 400), [bob])
    }

    func testUnknownAndRemovedBotsDoNotGetHeartbeats() {
        var scheduler = tracked()
        scheduler.remove(bob)
        XCTAssertEqual(scheduler.takeDueHeartbeats(readyAgentIDs: [bob, builder], at: start.addingTimeInterval(1_800)), [])
    }

    func testIntervalIsBounded() {
        XCTAssertEqual(AgentHeartbeatConfiguration(intervalMinutes: -1).intervalMinutes, 1)
        XCTAssertEqual(AgentHeartbeatConfiguration(intervalMinutes: Int.max).intervalMinutes, 1_440)
    }

    /// The host keeps whether heartbeats come and how often; whose are off is in each bot's agent.json.
    func testPreferencesPersistAndMissingPreferencesDefaultToOn() {
        let suite = "Noodle.HeartbeatTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AgentHeartbeatConfiguration.load(from: defaults), .init())
        let configured = AgentHeartbeatConfiguration(isEnabled: false, intervalMinutes: 45, disabledAgentIDs: [bob])
        configured.save(to: defaults)
        XCTAssertEqual(AgentHeartbeatConfiguration.load(from: defaults), .init(isEnabled: false, intervalMinutes: 45))
        XCTAssertNil(defaults.object(forKey: "Noodle.heartbeat.disabledAgents"))
    }

    func testHeartbeatIsNotMistakenForAnInboxChange() {
        XCTAssertTrue(AgentWakeReason.heartbeat.eventText.hasPrefix("<noodle-event type=\"heartbeat\" skill=\".agents/skills/messenger/SKILL.md\" />"))
        XCTAssertEqual(AgentWakeReason.inboxChanged.eventText, "<noodle-event type=\"inbox-changed\" skill=\".agents/skills/messenger/SKILL.md\" />")
        XCTAssertEqual(AgentWakeReason.runtimeRecovered.eventText, "<noodle-event type=\"runtime-recovered\" skill=\".agents/skills/messenger/SKILL.md\" />")
        XCTAssertTrue(AgentWakeReason.heartbeatInstructions.contains("finish silently"))
        XCTAssertTrue(AgentWakeReason.heartbeatInstructions.contains("does not authorize"))
        XCTAssertTrue(AgentWakeReason.recoveryInstructions.contains("interrupted task"))
        XCTAssertTrue(AgentWakeReason.recoveryInstructions.contains("Verify what already completed before repeating consequential side effects"))
        XCTAssertTrue(AgentWakeReason.recoveryInstructions.contains("app quit or was killed"))
        XCTAssertTrue(AgentWakeReason.recoveryInstructions.contains("do not wait for the user to repeat the request"))
    }

    /// The guidance is read once per session, so each heartbeat names the file to work from.
    func testEveryHeartbeatPointsAtAssignments() {
        XCTAssertTrue(AgentWakeReason.heartbeat.eventText.contains("assignments.md"))
        XCTAssertFalse(AgentWakeReason.wake.eventText.contains("assignments.md"))
        XCTAssertFalse(AgentWakeReason.inboxChanged.eventText.contains("assignments.md"))
    }

    func testOrganizeIsAskedForAndNotScheduled() {
        XCTAssertTrue(AgentWakeReason.organize.eventText.hasPrefix("<noodle-event type=\"organize\" skill=\".agents/skills/messenger/SKILL.md\" />"))
        XCTAssertFalse(AgentWakeReason.organize.isScheduled)
    }

    private func tracked() -> AgentHeartbeatScheduler {
        var scheduler = AgentHeartbeatScheduler()
        scheduler.recordActivity(for: bob, at: start)
        return scheduler
    }

    private func due(_ scheduler: inout AgentHeartbeatScheduler, after seconds: TimeInterval) -> [UUID] {
        scheduler.takeDueHeartbeats(readyAgentIDs: [bob], at: start.addingTimeInterval(seconds))
    }
}
