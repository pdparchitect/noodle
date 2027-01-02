// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleRuntime
import NoodleRuntimeSettings

/// A bot whose harness runs out of usage continues on the next one in Settings › Harnesses, and comes back later.
@MainActor final class HarnessFallbackTests: XCTestCase {
    private func fixture(fallbacks: [HarnessProvider] = [.codex, .claudeCode]) throws -> RuntimeCoordinatorFixture {
        let f = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        f.runtime.harnesses.setFallbacks(fallbacks)
        f.runtime.harnesses.setFallback(on: true)
        return f
    }

    private func codexBot(_ f: RuntimeCoordinatorFixture) throws -> AgentRecord {
        var agent = try f.agent("Ada", harness: .codex)
        agent.modelIdentifier = "gpt-5.5"
        agent.reasoningEffort = "high"
        return agent
    }

    func testSignedOutFallbackWaitsForTheOriginalUsageReset() async throws {
        let f = try fixture(fallbacks: []), agent = try f.agent(harness: .claudeCode)
        let spare = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
        f.runtime.harnesses.setUsageRetries(.init(provider: .claudeCode, profile: spare.id), on: true)
        var lines: [String] = [], paused: [UUID] = [], checks = 0
        f.runtime.onHarnessSwitch = { lines.append($1) }
        f.runtime.onPaused = { paused.append($0) }
        f.runtime.checkSignIn = { _ in checks += 1; return false }
        let original = try f.start(agent)
        original.hasInterruptedWork = true
        let reset = f.clock.date + 180
        original.transition(.failed, failure: .usageLimit, usageResetsAt: reset)
        try await f.clock.waitUntil { !paused.isEmpty || f.factory.processes.count > 1 }
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(paused, [agent.id])
        XCTAssertTrue(lines.isEmpty)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 1)
        f.clock.date = reset + 1
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertNil(f.factory.processes.last?.launch.profileOverride)
        XCTAssertTrue(f.factory.processes.last?.launch.recoverInterruptedWork == true)
    }

    /// A relaunch keeps what it learned: the bot starts on the login it moved to, while its own is still used up,
    /// and says nothing new in its conversation.
    func testARelaunchStartsOnTheFallbackWithoutAnnouncingItAgain() throws {
        let f = try fixture(), agent = try codexBot(f)
        var lines: [String] = []
        f.runtime.onHarnessSwitch = { lines.append($1) }
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date + 3 * 86_400)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertEqual(lines.count, 1)
        f.runtime.stopAll()

        let relaunched = AgentRuntimeCoordinator(discovery: f.discovery, defaults: f.defaults, harnesses: f.runtime.harnesses,
                                                 makeProcess: { f.factory.make($0) }, now: { f.clock.date })
        relaunched.onHarnessSwitch = { lines.append($1) }
        relaunched.start(agent: agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertEqual(relaunched.runningHarness(for: agent.id), .claudeCode)
        XCTAssertEqual(lines.count, 1)
        relaunched.stopAll()
    }

    /// A bot that cannot continue because its fallback login is signed out says so where it shows its pause.
    func testAPauseSaysWhichFallbackNeedsSignIn() async throws {
        let f = try fixture(fallbacks: []), agent = try f.agent(harness: .claudeCode)
        let bedrock = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Bedrock")
        f.runtime.harnesses.setUsageRetries(.init(provider: .claudeCode, profile: bedrock.id), on: true)
        var paused: [UUID] = []
        f.runtime.onPaused = { paused.append($0) }
        f.runtime.checkSignIn = { _ in false }
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date + 3600)
        try await f.clock.waitUntil { !paused.isEmpty }
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).pauseSummary, "Paused: Bedrock needs sign-in · usage limit reached")
    }

    /// That pause offers the fallback's sign-in rather than Kick, and signing it in lets the bot go on there.
    func testAPausedBotSignsInItsFallbackAndContinuesOnIt() async throws {
        let f = try fixture(fallbacks: []), agent = try f.agent(harness: .claudeCode)
        let bedrock = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Bedrock")
        let login = HarnessFallbackTarget(provider: .claudeCode, profile: bedrock.id)
        f.runtime.harnesses.setUsageRetries(login, on: true)
        var paused: [UUID] = [], signedIn = false
        f.runtime.onPaused = { paused.append($0) }
        f.runtime.checkSignIn = { $0 != login || signedIn }
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date + 3600)
        try await f.clock.waitUntil { !paused.isEmpty }

        let pause = ConversationPause.of(BotConversation(displayName: agent.displayName, kind: .direct, participantIDs: [agent.id]),
                                         participants: [agent], runtime: f.runtime, waitsForKick: { _ in true }, canUnsuspend: { _ in false })
        XCTAssertEqual(pause?.action, .signIn(agent))
        XCTAssertEqual(f.runtime.signInRequest(agent: agent)?.fallbackLogin, login)

        signedIn = true
        f.runtime.retryAfterSignIn(provider: .claudeCode, profile: bedrock.id, agents: [agent], repository: f.repository)
        try await f.clock.waitUntil { f.factory.processes.count == 2 }
        try f.factory.processes.last?.transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date + 3600)
        try await f.clock.waitUntil { f.factory.processes.count == 3 }
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, bedrock.id)
    }

    func testFallbackIsAnnouncedOnlyWhenTheNewRuntimeIsReady() throws {
        let f = try fixture(), agent = try codexBot(f)
        let original = try f.start(agent)
        original.automaticallyStops = false
        var lines: [String] = []
        f.runtime.onHarnessSwitch = { lines.append($1) }
        original.transition(.failed, failure: .usageLimit)
        XCTAssertTrue(lines.isEmpty)
        XCTAssertNil(f.runtime.activity.log(for: agent.id).fallbackLogin)
        original.finishStop(true)
        XCTAssertEqual(lines, ["Codex is out of usage, continuing on Claude Code"])
        XCTAssertEqual(f.runtime.activity.log(for: agent.id).fallbackLogin, "Claude Code")
    }

    func testRefusedFallbackStartDoesNotAnnounceASwitch() throws {
        let f = try fixture(), agent = try codexBot(f)
        let original = try f.start(agent)
        original.hasInterruptedWork = true
        var lines: [String] = []
        f.runtime.onHarnessSwitch = { lines.append($1) }
        f.factory.startRefusedUntil = f.clock.date + 300
        let reset = f.clock.date + 180
        original.transition(.failed, failure: .usageLimit, usageResetsAt: reset)
        XCTAssertTrue(lines.isEmpty)
        XCTAssertNil(f.runtime.activity.log(for: agent.id).fallbackLogin)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .usageLimit)
        f.factory.startRefusedUntil = nil
        f.runtime.refresh(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .usageLimit)
        f.clock.date = reset + 1
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
        XCTAssertEqual(f.factory.processes.last?.launch.recoverInterruptedWork, true)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).phase, .ready)
        XCTAssertTrue(lines.isEmpty)
    }

    func testChecksEachFallbackLoginAndSkipsAnUnknownOrSignedOutProfile() async throws {
        let f = try fixture(fallbacks: []), agent = try f.agent(harness: .claudeCode)
        let targets = try ["Signed out", "Unknown", "Ready"].map { name in
            let profile = try f.repository.harnessProfiles.create(provider: .claudeCode, named: name)
            return HarnessFallbackTarget(provider: .claudeCode, profile: profile.id)
        }
        f.runtime.harnesses.setFallbackTargets(targets)
        var checks: [HarnessFallbackTarget] = [], lines: [String] = []
        f.runtime.onHarnessSwitch = { lines.append($1) }
        f.runtime.checkSignIn = { target in
            checks.append(target)
            if target == targets[1] { return nil }
            return target == targets[2]
        }
        try f.start(agent).transition(.failed, failure: .usageLimit)
        try await f.clock.waitUntil { f.factory.processes.count == 2 }
        XCTAssertEqual(checks, targets)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, targets[2].profile)
        XCTAssertEqual(lines, ["Claude Code is out of usage, continuing on Claude Code · Ready"])
    }

    func testPlanChangeDuringSignInCheckCannotStartRemovedFallback() async throws {
        let f = try fixture(), agent = try codexBot(f)
        var paused: [UUID] = []
        f.runtime.onPaused = { paused.append($0) }
        f.runtime.checkSignIn = { [weak runtime = f.runtime] target in
            XCTAssertEqual(target, HarnessFallbackTarget(provider: .claudeCode))
            runtime?.harnesses.setFallback(on: false)
            return true
        }
        try f.start(agent).transition(.failed, failure: .usageLimit)
        try await f.clock.waitUntil { !paused.isEmpty }
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
    }

    func testSignedOutProfileIsSkippedAtIdleUntilSignInOrTheNextCheck() async throws {
        let f = try fixture(fallbacks: [.codex]), agent = try f.agent(harness: .claudeCode)
        let profile = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
        let spare = HarnessFallbackTarget(provider: .claudeCode, profile: profile.id)
        f.runtime.harnesses.setUsageRetries(spare, on: true)
        var signedIn = false
        f.runtime.checkSignIn = { $0 != spare || signedIn }
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date + 3600)
        try await f.clock.waitUntil { f.factory.processes.count == 2 }
        let fallback = try XCTUnwrap(f.runtime.harnessFallbacks[agent.id])
        XCTAssertEqual(fallback.current, .codex)
        XCTAssertGreaterThan(fallback.refusedUntil[spare] ?? .distantPast, f.clock.date)
        signedIn = true
        f.runtime.retryAfterSignIn(provider: .claudeCode, profile: profile.id, agents: [agent], repository: f.repository)
        f.factory.processes.last?.canReceiveHeartbeat = true
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        try await f.clock.waitUntil { f.factory.processes.count == 3 }
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, profile.id)
    }

    func testAnExhaustedNamedProfileContinuesOnTheSameHarnessDefaultLogin() throws {
        let f = try fixture(fallbacks: [.codex])
        let agent = try codexBot(f)
        let profiles = HarnessProfileStore(root: f.repository.rootURL)
        f.runtime.harnessProfiles = profiles
        let work = try profiles.create(provider: .codex, named: "Work")
        try f.repository.updateAgentHarnessProfile(agent, profile: work.id)

        try f.start(agent).transition(.failed, failure: .usageLimit)

        XCTAssertEqual(f.factory.processes.count, 2, "Another profile on the same harness can still have usage")
        XCTAssertEqual(f.runtime.runningHarness(for: agent.id), .codex)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, HarnessProfileStore.defaultID(.codex))
        XCTAssertEqual(f.factory.processes.last?.configuration.modelIdentifier, agent.modelIdentifier)
        XCTAssertEqual(try f.repository.loadAgentHarnessProfile(agent), work.id, "Fallback must preserve the bot's chosen login")
    }

    func testNamedProfilesSwitchInOrderTrackTheirOwnUsageAndReturnToTheSavedLogin() throws {
        let f = try fixture(fallbacks: [])
        let agent = try codexBot(f)
        let profiles = f.repository.harnessProfiles
        let first = try profiles.create(provider: .codex, named: "First")
        let second = try profiles.create(provider: .codex, named: "Second")
        let third = try profiles.create(provider: .codex, named: "Third")
        try f.repository.updateAgentHarnessProfile(agent, profile: first.id)
        f.runtime.harnesses.setFallbackTargets([first, second, third].map { HarnessFallbackTarget(provider: .codex, profile: $0.id) })
        var lines: [String] = []
        f.runtime.onHarnessSwitch = { lines.append($1) }
        let start = f.clock.date
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: start.addingTimeInterval(60))
        let secondProcess = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(secondProcess.launch.profileOverride, second.id)
        XCTAssertEqual(secondProcess.configuration.modelIdentifier, agent.modelIdentifier)
        XCTAssertEqual(secondProcess.configuration.reasoningEffort, agent.reasoningEffort)
        secondProcess.launch.onActivity(["method": "account/rateLimits/updated", "params": ["rateLimits": [
            "primary": ["usedPercent": 100, "windowDurationMins": 300, "resetsAt": start.addingTimeInterval(7200).timeIntervalSince1970]]]])
        XCTAssertEqual(f.runtime.subscriptionUsage.usage(.codex, profile: second.id)?.windows.first?.usedPercent, 100)
        XCTAssertNil(f.runtime.subscriptionUsage.usage(.codex, profile: nil))
        XCTAssertNotNil(f.runtime.usageReturns(.codex, profile: first.id))
        XCTAssertNil(f.runtime.usageReturns(.codex, profile: third.id))
        secondProcess.transition(.failed, failure: .usageLimit)
        let thirdProcess = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(thirdProcess.launch.profileOverride, third.id)
        XCTAssertEqual(lines, ["Codex · First is out of usage, continuing on Codex · Second",
                               "Codex · Second is out of usage, continuing on Codex · Third"])
        f.runtime.refresh(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 3)
        f.clock.date = start.addingTimeInterval(31 * 60)
        thirdProcess.canReceiveHeartbeat = true
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 4)
        XCTAssertNil(f.factory.processes.last?.launch.profileOverride)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
        XCTAssertEqual(try profiles.selected(workspace: f.repository.directory(for: agent), provider: .codex)?.id, first.id)
    }

    func testExhaustedAndDeletedProfilesAreSkippedWithoutBlockingOtherProfiles() throws {
        let f = try fixture(fallbacks: []), agent = try codexBot(f)
        let profiles = f.repository.harnessProfiles
        let exhausted = try profiles.create(provider: .codex, named: "Exhausted")
        let deleted = try profiles.create(provider: .codex, named: "Deleted")
        let available = try profiles.create(provider: .codex, named: "Available")
        f.runtime.harnesses.setFallbackTargets([exhausted, deleted, available].map { HarnessFallbackTarget(provider: .codex, profile: $0.id) })
        try profiles.delete(deleted)
        f.runtime.subscriptionUsage.record(SubscriptionUsage(windows: [SubscriptionUsageWindow(id: "primary", minutes: 300,
            usedPercent: 100, resetsAt: f.clock.date.addingTimeInterval(3600))], updatedAt: f.clock.date), provider: .codex, profile: exhausted.id)
        try f.start(agent).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, available.id)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 2, "All eligible logins are now exhausted")
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .usageLimit)
    }

    func testRefusedFallbackProfilesAreNotRetriedInACycle() throws {
        let f = try fixture(fallbacks: []), agent = try codexBot(f)
        let profiles = try ["One", "Two", "Three"].map { try f.repository.harnessProfiles.create(provider: .codex, named: $0) }
        f.runtime.harnesses.setFallbackTargets(profiles.map { HarnessFallbackTarget(provider: .codex, profile: $0.id) })
        try f.start(agent).transition(.failed, failure: .usageLimit)
        for _ in profiles { try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired) }
        XCTAssertEqual(f.factory.processes.count, 4)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .authenticationRequired)
    }

    /// The Usage window breaks usage down by login, so each sample names the one the bot actually ran on.
    func testUsageIsRecordedAgainstTheLoginTheBotRanOn() throws {
        let f = try fixture(fallbacks: []), agent = try codexBot(f)
        let spare = try f.repository.harnessProfiles.create(provider: .codex, named: "Spare")
        f.runtime.harnesses.setFallbackTargets([HarnessFallbackTarget(provider: .codex, profile: spare.id)])
        var samples: [UsageSample] = []
        f.runtime.onUsage = { samples.append($0) }
        func report(_ process: RuntimeProcessFixture, turn: String) {
            process.launch.onActivity(["method": "thread/tokenUsage/updated", "params": ["threadId": "t", "turnId": turn,
                "tokenUsage": ["last": ["inputTokens": 5], "total": ["inputTokens": 5]]]])
        }
        let primary = try f.start(agent)
        report(primary, turn: "first")
        primary.transition(.failed, failure: .usageLimit)
        report(try XCTUnwrap(f.factory.processes.last), turn: "second")
        XCTAssertEqual(samples.map(\.profile), [HarnessProfileStore.defaultID(.codex), spare.id])
    }

    func testCrossHarnessFallbackUsesTheSelectedProfileAndItsDefaultModel() throws {
        let f = try fixture(fallbacks: []), agent = try codexBot(f)
        let work = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Work")
        f.runtime.harnesses.setFallbackTargets([HarnessFallbackTarget(provider: .claudeCode, profile: work.id)])
        try f.start(agent).transition(.failed, failure: .usageLimit)
        let process = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(process.launch.provider, .claudeCode)
        XCTAssertEqual(process.launch.profileOverride, work.id)
        XCTAssertNil(process.configuration.modelIdentifier)
        XCTAssertNil(process.configuration.reasoningEffort)
    }

    func testExpiredPrimaryLoginSwitchesHarnessAndCarriesUnfinishedWork() throws {
        let f = try fixture(), agent = try codexBot(f)
        let original = try f.start(agent)
        let codex = session(f, agent, .codex), claude = session(f, agent, .claudeCode)
        try save(codex)
        try save(claude)
        try save(codex.appendingPathExtension("unfinished"))
        original.hasInterruptedWork = true

        original.transition(.failed, failure: .authenticationRequired)

        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertEqual(f.factory.processes.last?.launch.recoverInterruptedWork, true)
        XCTAssertFalse(exists(claude), "The old fallback session missed the work on the primary")
        XCTAssertTrue(exists(claude.appendingPathExtension("handoff")))
        XCTAssertTrue(exists(claude.appendingPathExtension("unfinished")))
        XCTAssertFalse(exists(codex.appendingPathExtension("unfinished")))
    }

    func testADefaultLoginProbeFailureDoesNotBlockANamedFallbackProfile() async throws {
        let f = try fixture(fallbacks: []), agent = try codexBot(f)
        let profile = try f.repository.harnessProfiles.create(provider: .codex, named: "Other")
        f.runtime.harnesses.setFallbackTargets([.init(provider: .codex, profile: profile.id)])
        // The fixture executable exits without reporting models for the Default login.
        f.runtime.harnessProfiles = f.repository.harnessProfiles
        f.runtime.refreshCapabilities()
        try await f.clock.waitUntil { !f.runtime.isLoadingCapabilities }
        XCTAssertNotNil(f.runtime.capabilityErrors[.codex])
        try f.start(agent).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 2, "The separate profile can work even when the Default login probe failed")
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, profile.id)
    }

    func testAFallbackProfileWhoseUsageHasResetCanBeUsedAgain() throws {
        let f = try fixture(fallbacks: []), agent = try codexBot(f)
        let work = try f.repository.harnessProfiles.create(provider: .codex, named: "Work")
        let home = try f.repository.harnessProfiles.create(provider: .codex, named: "Home")
        f.runtime.harnesses.setFallbackTargets([work, home].map { .init(provider: .codex, profile: $0.id) })
        let start = f.clock.date
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: start.addingTimeInterval(3 * 3600))
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit, usageResetsAt: start.addingTimeInterval(60))
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, home.id)
        f.clock.date = start.addingTimeInterval(120)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 4)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, work.id, "Work has usage again while the saved login is still exhausted")
    }

    func testPlanRetriesRecoveredClaudeProfileBeforeLeavingClaude() throws {
        let f = try fixture(fallbacks: []), agent = try f.agent(harness: .claudeCode)
        let first = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "First")
        let second = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Second")
        f.runtime.fallbackTargets = { _ in [
            .init(provider: .codex), .init(provider: .claudeCode, profile: first.id), .init(provider: .claudeCode, profile: second.id)
        ] }
        let now = f.clock.date
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: now.addingTimeInterval(3600))
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, first.id)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit, usageResetsAt: now.addingTimeInterval(60))
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, second.id)
        f.clock.date = now.addingTimeInterval(61)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, first.id)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
    }

    func testEditingSavedProfileDuringSameHarnessFallbackReplacesTheActualProcess() throws {
        let f = try fixture(fallbacks: []), agent = try f.agent(harness: .claudeCode)
        let spare = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
        let chosen = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Chosen")
        f.runtime.harnesses.setUsageRetries(.init(provider: .claudeCode, profile: spare.id), on: true)
        try f.start(agent).transition(.failed, failure: .authenticationRequired)
        let old = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(old.launch.profileOverride, spare.id)
        old.automaticallyStops = false
        try f.repository.updateAgentHarnessProfile(agent, profile: chosen.id)
        f.runtime.refresh(agents: [agent], repository: f.repository)
        XCTAssertEqual(old.stops, 1)
        XCTAssertEqual(f.factory.processes.count, 2)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertNil(f.factory.processes.last?.launch.profileOverride)
        XCTAssertEqual(f.runtime.runningProfile(for: agent, repository: f.repository), chosen.id)
        XCTAssertNil(f.runtime.activity.log(for: agent.id).fallbackLogin)
    }

    func testRestartAfterProfileEditDropsOldFallbackBeforeLaunching() throws {
        let f = try fixture(fallbacks: []), agent = try f.agent(harness: .claudeCode)
        let spare = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
        let chosen = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Chosen")
        f.runtime.harnesses.setUsageRetries(.init(provider: .claudeCode, profile: spare.id), on: true)
        try f.start(agent).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, spare.id)
        try f.repository.updateAgentHarnessProfile(agent, profile: chosen.id)
        f.runtime.restart(agent: agent, repository: f.repository)
        XCTAssertNil(f.runtime.harnessFallbacks[agent.id])
        XCTAssertNil(f.factory.processes.last?.launch.profileOverride)
        XCTAssertEqual(f.runtime.runningProfile(for: agent, repository: f.repository), chosen.id)
    }

    func testUsageLimitContinuesOnTheNextHarnessAndSaysSo() throws {
        let f = try fixture(), agent = try codexBot(f)
        var lines: [String] = [], paused: [UUID] = []
        f.runtime.onHarnessSwitch = { id, line in XCTAssertEqual(id, agent.id); lines.append(line) }
        f.runtime.onPaused = { paused.append($0) }
        let codex = try f.start(agent)

        codex.transition(.failed, detail: "Codex reached its usage limit", failure: .usageLimit)

        let claude = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(claude.launch.provider, .claudeCode)
        XCTAssertEqual(claude.configuration.harnessIdentifier, HarnessProvider.claudeCode.rawValue)
        XCTAssertNil(claude.configuration.modelIdentifier, "The fallback uses its harness's default model")
        XCTAssertNil(claude.configuration.reasoningEffort)
        XCTAssertEqual(lines, ["Codex is out of usage, continuing on Claude Code"])
        XCTAssertEqual(paused, [], "A bot that continues elsewhere is not paused")
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).phase, .ready)
        XCTAssertEqual(f.runtime.runningHarness(for: agent.id), .claudeCode)
        XCTAssertEqual(try f.repository.loadAgents().first { $0.id == agent.id }?.harnessIdentifier,
                       HarnessProvider.codex.rawValue, "The switch is runtime state, not saved with the bot")

        f.runtime.refresh(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2, "Refreshing with the saved bot must not undo the switch")
    }

    func testBusyErrorsAndAnOffSettingDoNotSwitch() throws {
        let off = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in off.cleanUp() }
        off.runtime.harnesses.setFallbacks([.codex, .claudeCode])
        var paused: [UUID] = []
        off.runtime.onPaused = { paused.append($0) }
        let agent = try off.agent(harness: .codex)
        try off.start(agent).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(off.factory.processes.count, 1, "Off by default")
        XCTAssertEqual(paused, [agent.id])

        let f = try fixture(), bot = try codexBot(f), codex = try f.start(bot)
        codex.transition(.failed, detail: "The Codex model service is busy.")
        XCTAssertNil(f.runtime.runningHarness(for: bot.id))
        XCTAssertTrue(f.factory.processes.allSatisfy { $0.launch.provider == .codex })
    }

    func testOnlyHarnessesThatAreOnInstalledAndHaveUsageLeftAreUsed() throws {
        let f = try fixture(fallbacks: [.grokBuild, .claudeCode])
        let agent = try codexBot(f)
        var paused: [UUID] = []
        f.runtime.onPaused = { paused.append($0) }
        f.runtime.subscriptionUsage.record(SubscriptionUsage(windows: [SubscriptionUsageWindow(id: "five_hour", minutes: 300,
            usedPercent: 100, resetsAt: f.clock.date.addingTimeInterval(3600))], updatedAt: f.clock.date), provider: .claudeCode, profile: nil)
        f.runtime.setHarness(.grokBuild, on: false)

        try f.start(agent).transition(.failed, failure: .usageLimit)

        XCTAssertEqual(f.factory.processes.count, 1, "Grok Build is off and Claude Code is out of usage too")
        XCTAssertEqual(paused, [agent.id], "With nowhere to go the bot pauses as before")
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
    }

    func testAFallbackThatRunsOutTooPausesWhenNothingIsLeft() throws {
        let f = try fixture(), agent = try codexBot(f)
        var paused: [UUID] = []
        f.runtime.onPaused = { paused.append($0) }
        try f.start(agent).transition(.failed, failure: .usageLimit)
        let claude = try XCTUnwrap(f.factory.processes.last)
        claude.transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 2, "Codex is still out of usage")
        XCTAssertEqual(paused, [agent.id])
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .usageLimit)
    }

    /// A bot whose fallback refused it, with nothing left, waits for sign-in on that fallback:
    /// signing in there retries it, signing in to its own login, still out of usage, does not.
    func testOnlySigningInToTheFallbackThatRefusedItRetriesTheBot() throws {
        let f = try fixture(), agent = try codexBot(f)
        try f.start(agent).transition(.failed, failure: .usageLimit)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .authenticationRequired)
        XCTAssertEqual(f.runtime.runningHarness(for: agent.id), .claudeCode)

        f.runtime.retryAfterSignIn(provider: .codex, profile: nil, agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2, "Its own login is still out of usage")
        f.runtime.retryAfterSignIn(provider: .claudeCode, profile: nil, agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).phase, .ready)
    }

    func testReturnsAtAnIdlePointOnceTheResetAndTheCooldownHavePassed() throws {
        let f = try fixture(), agent = try codexBot(f)
        var lines: [String] = []
        f.runtime.onHarnessSwitch = { lines.append($1) }
        let start = f.clock.date
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: start.addingTimeInterval(10 * 60))
        let claude = try XCTUnwrap(f.factory.processes.last)
        claude.canReceiveHeartbeat = true

        f.clock.date = start.addingTimeInterval(11 * 60)
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2, "A primary that just reset waits out the cooldown")

        f.clock.date = start.addingTimeInterval(31 * 60)
        claude.canReceiveHeartbeat = false
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2, "A bot at work is never switched")

        claude.canReceiveHeartbeat = true
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        let codex = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertEqual(codex.launch.provider, .codex)
        XCTAssertEqual(codex.configuration, agent, "Back on its own harness, model and effort")
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
        XCTAssertEqual(lines.last, "Back on Codex")
    }

    func testAPrimaryThatRunsOutAgainSoonAfterReturningWaitsLonger() throws {
        let f = try fixture(), agent = try codexBot(f)
        let start = f.clock.date
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: start.addingTimeInterval(60))
        try XCTUnwrap(f.factory.processes.last).canReceiveHeartbeat = true
        f.clock.date = start.addingTimeInterval(31 * 60)
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))

        // Out again five minutes after coming back: the next stay away is twice as long.
        f.clock.date = start.addingTimeInterval(36 * 60)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date.addingTimeInterval(60))
        XCTAssertEqual(f.runtime.runningHarness(for: agent.id), .claudeCode)
        let claude = try XCTUnwrap(f.factory.processes.last)
        claude.canReceiveHeartbeat = true
        f.clock.date = start.addingTimeInterval(67 * 60)
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.runtime.runningHarness(for: agent.id), .claudeCode, "Thirty minutes is not enough after a flap")
        f.clock.date = start.addingTimeInterval(97 * 60)
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
    }

    func testKickGoesBackToTheBotsOwnHarness() throws {
        let f = try fixture(), agent = try codexBot(f)
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date.addingTimeInterval(3 * 3600))
        XCTAssertEqual(f.runtime.runningHarness(for: agent.id), .claudeCode)

        XCTAssertNil(f.runtime.kick(agent: agent, repository: f.repository), "Going back needs no confirmation")

        let codex = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertEqual(codex.launch.provider, .codex)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
    }

    func testTheSwitchAndTheReturnAreLoggedWithTheLoginInUse() throws {
        let f = try fixture(), agent = try codexBot(f)
        let log = f.runtime.activity.log(for: agent.id)
        try f.start(agent).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date.addingTimeInterval(3 * 3600))
        XCTAssertTrue(log.entries.contains { $0.title == "Codex is out of usage, continuing on Claude Code" })
        XCTAssertEqual(log.fallbackLogin, "Claude Code")

        _ = f.runtime.kick(agent: agent, repository: f.repository)
        XCTAssertEqual(log.entries.last { $0.title.hasPrefix("Back on") }?.title, "Back on Codex")
        XCTAssertNil(log.fallbackLogin)
    }

    func testTheLoginInUseNamesTheFallbackProfile() throws {
        let f = try fixture(fallbacks: []), agent = try codexBot(f)
        let spare = try f.repository.harnessProfiles.create(provider: .codex, named: "Spare")
        f.runtime.harnesses.setUsageRetries(.init(provider: .codex, profile: spare.id), on: true)
        try f.start(agent).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.runtime.activity.log(for: agent.id).fallbackLogin, "Codex · Spare")
    }

    private func session(_ f: RuntimeCoordinatorFixture, _ agent: AgentRecord, _ provider: HarnessProvider, extended: Bool? = nil) -> URL {
        f.repository.storage(for: agent.id).sessionState(provider: provider,
            extendedAccess: extended ?? f.runtime.accessConfiguration.isExtended(for: agent))
    }
    private func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: url)
    }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testASwitchStartsTheOtherHarnessCaughtUpInsteadOfResumingItsOldSession() throws {
        let f = try fixture(), agent = try codexBot(f)
        let codex = session(f, agent, .codex), claude = session(f, agent, .claudeCode)
        let first = try f.start(agent)
        try save(codex)
        try save(claude) // Left over from an earlier stay on Claude Code.

        first.transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date.addingTimeInterval(3 * 3600))
        XCTAssertEqual(f.runtime.runningHarness(for: agent.id), .claudeCode)
        XCTAssertFalse(exists(claude), "Claude Code's old session missed everything since that stay")
        XCTAssertTrue(exists(claude.appendingPathExtension("handoff")), "The new session catches up from the conversation")

        try save(claude)
        _ = f.runtime.kick(agent: agent, repository: f.repository)
        XCTAssertNil(f.runtime.runningHarness(for: agent.id))
        XCTAssertFalse(exists(codex), "Codex's session from before the switch missed the work done on Claude Code")
        XCTAssertTrue(exists(codex.appendingPathExtension("handoff")))
    }

    func testARestartOnTheSameHarnessKeepsItsSession() throws {
        let f = try fixture(), agent = try codexBot(f), codex = session(f, agent, .codex)
        try f.start(agent)
        try save(codex)
        f.runtime.restart(agent: agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertTrue(exists(codex))
        XCTAssertFalse(exists(codex.appendingPathExtension("handoff")))
    }

    func testChangingAccessCatchesUpAndCarriesTheUnfinishedTurn() throws {
        let f = try fixture(), agent = try codexBot(f)
        let restricted = session(f, agent, .codex, extended: false), unrestricted = session(f, agent, .codex, extended: true)
        try f.start(agent)
        try save(restricted)
        try save(unrestricted) // Left over from an earlier time with unrestricted access.
        try save(restricted.appendingPathExtension("unfinished"))

        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertTrue(f.runtime.accessConfiguration.isExtended(for: agent))
        XCTAssertFalse(exists(unrestricted))
        XCTAssertTrue(exists(unrestricted.appendingPathExtension("handoff")))
        XCTAssertTrue(exists(unrestricted.appendingPathExtension("unfinished")), "The interrupted turn continues in the new session")
        XCTAssertFalse(exists(restricted.appendingPathExtension("unfinished")))
    }

    func testTheSwitchPostsASystemLineInTheBotsConversation() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        f.store.runtime.harnesses.setFallbacks([.codex, .claudeCode])
        f.store.runtime.harnesses.setFallback(on: true)
        f.store.runtime.checkSignIn = { $0 == HarnessFallbackTarget(provider: .claudeCode) }
        try f.runtime.start(f.a).transition(.failed, failure: .usageLimit)
        try await f.runtime.clock.waitUntil { !f.store.messages(for: f.directA).isEmpty }

        let line = try XCTUnwrap(f.store.messages(for: f.directA).last)
        XCTAssertEqual(line.author, .system)
        XCTAssertEqual(line.body, "Codex is out of usage, continuing on Claude Code")
        XCTAssertEqual(try f.repository.loadMessages(conversationID: f.directA.id).last?.id, line.id)
    }
}
