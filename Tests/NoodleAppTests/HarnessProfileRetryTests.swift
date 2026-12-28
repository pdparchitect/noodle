// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import NoodleRuntime

@MainActor final class HarnessProfileRetryTests: XCTestCase {
    private func fixture() throws -> RuntimeCoordinatorFixture {
        let f = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        return f
    }

    private func runtime(_ f: RuntimeCoordinatorFixture, eligible: [HarnessProfile]) -> AgentRuntimeCoordinator {
        f.defaults.set(eligible.map { "\($0.provider.rawValue)/\($0.id.uuidString)" }, forKey: "Noodle.harness.usageRetryProfiles")
        let runtime = AgentRuntimeCoordinator(discovery: f.discovery, defaults: f.defaults,
            harnesses: HarnessSelection(defaults: f.defaults), makeProcess: { f.factory.make($0) },
            inspectHost: { _ in throw CancellationError() }, sleep: { try await f.clock.sleep($0) }, now: { f.clock.date })
        addTeardownBlock { @MainActor in runtime.stopAll() }
        return runtime
    }

    func testLateClaude401RecoversOnTheRenewedLoginBeforeUsingCodex() async throws {
        let f = try fixture(), agent = try f.agent(harness: .claudeCode)
        let workspace = f.repository.directory(for: agent)
        let profiles = f.repository.harnessProfiles
        let profile = try profiles.defaultProfile(.claudeCode)
        let home = profiles.loginHome(profile)
        let old = Data(#"{"claudeAiOauth":{"accessToken":"old"}}"#.utf8)
        let fresh = Data(#"{"claudeAiOauth":{"accessToken":"fresh"}}"#.utf8)
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, secret: { _, _ in old })
        let selection = HarnessSelection(defaults: f.defaults)
        selection.setFallbacks([.codex])
        selection.setFallback(on: true)
        var launches: [HarnessProvider] = [], wires: [HarnessWire] = []
        let runtime = AgentRuntimeCoordinator(discovery: f.discovery, defaults: f.defaults, harnesses: selection,
            makeProcess: { launch in
                launches.append(launch.provider)
                guard launch.provider == .claudeCode else { return f.factory.make(launch) }
                let wire = HarnessWire()
                wires.append(wire)
                return launch.makeProcess(connect: { wire })
            }, inspectHost: { _ in throw CancellationError() }, sleep: { try await f.clock.sleep($0) }, now: { f.clock.date })
        defer { runtime.stopAll() }
        let state = AgentStorageLayout(workspace: workspace).sessionState(provider: .claudeCode, extendedAccess: false)
        var turn = AgentTurnRecovery(sessionStateURL: state)
        try turn.begin()
        runtime.start(agent: agent, repository: f.repository)
        try await f.clock.waitUntil { wires.first?.count("user") == 1 }
        try RestrictedHarnessStorage.exchange(provider: .claudeCode, workspace: workspace, loginHome: home, secret: { _, _ in fresh })
        let result = ["type": "result", "is_error": true, "result": "API Error: 401 OAuth access token has expired."] as [String: Any]
        wires[0].emit(result)
        try await f.clock.waitUntil { launches.count > 1 || f.clock.waits.contains { $0.0 == .seconds(1) } }
        XCTAssertNil(RestrictedHarnessStorage.launchIssue(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                           secret: { _, _ in fresh }))
        XCTAssertTrue(turn.hasUnfinishedTurn)
        XCTAssertEqual(launches, [.claudeCode])
        guard launches == [.claudeCode] else { return }
        try await f.clock.next(.seconds(1)).resolve(.success(()))
        try await f.clock.waitUntil { wires.count == 2 && wires[1].count("user") == 1 }
        let request = try XCTUnwrap(try wires[1].last("user")["message"] as? [String: Any])
        let content = try XCTUnwrap(request["content"] as? [[String: String]])
        XCTAssertTrue(content.first?["text"]?.contains(AgentWakeReason.runtimeRecovered.eventText) == true)
        wires[1].emit(["type": "result", "is_error": false, "result": "done"])
        try await f.clock.waitUntil { runtime.snapshot(for: agent.id).phase == .ready }
        XCTAssertFalse(turn.hasUnfinishedTurn)
        XCTAssertEqual(launches, [.claudeCode, .claudeCode])

        // A 401 from a turn that actually started on the replacement still follows normal fallback.
        runtime.notify([agent], repository: f.repository)
        try await f.clock.waitUntil { wires[1].count("user") == 2 }
        wires[1].emit(result)
        try await f.clock.waitUntil { launches.count == 3 }
        XCTAssertEqual(launches.last, .codex)
        XCTAssertNotNil(RestrictedHarnessStorage.launchIssue(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                          secret: { _, _ in fresh }))
    }

    func testEligibleProfileRetriesOnTheSameHarnessWhileHarnessFallbackIsOff() throws {
        let f = try fixture()
        let backup = try f.repository.harnessProfiles.create(provider: .codex, named: "Backup")
        let runtime = runtime(f, eligible: [backup])
        var agent = try f.agent(harness: .codex)
        agent.modelIdentifier = "gpt-5.5"
        agent.reasoningEffort = "high"
        XCTAssertFalse(runtime.harnesses.fallbackIsOn)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, backup.id)
        XCTAssertEqual(f.factory.processes.last?.configuration, agent)
        XCTAssertNil(try f.repository.loadAgentHarnessProfile(agent))
    }

    func testExpiredSavedLoginTriesBothOptedInClaudeProfilesBeforePausing() throws {
        let f = try fixture()
        let first = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "First", now: f.clock.date)
        let second = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Second", now: f.clock.date + 1)
        let runtime = runtime(f, eligible: [first, second])
        let agent = try f.agent(harness: .claudeCode)
        var signInRequests: [UUID] = []
        runtime.onSignInRequired = { signInRequests.append($0) }
        runtime.start(agent: agent, repository: f.repository)
        let original = try XCTUnwrap(f.factory.processes.last)
        original.hasInterruptedWork = true

        original.transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, first.id)
        XCTAssertEqual(f.factory.processes.last?.launch.recoverInterruptedWork, true)
        XCTAssertEqual(runtime.snapshot(for: agent.id).phase, .ready)
        XCTAssertTrue(signInRequests.isEmpty)

        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, second.id)
        XCTAssertEqual(runtime.snapshot(for: agent.id).phase, .ready)
        XCTAssertTrue(signInRequests.isEmpty)

        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        XCTAssertEqual(f.factory.processes.count, 3, "Refused logins must not loop")
        XCTAssertEqual(runtime.snapshot(for: agent.id).failure, .authenticationRequired)
        XCTAssertEqual(signInRequests, [agent.id])
        XCTAssertNil(try f.repository.loadAgentHarnessProfile(agent))
    }

    func testRefusedStartupTriesOptedInProfilesWithoutLooping() throws {
        let f = try fixture()
        let first = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "First", now: f.clock.date)
        let second = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Second", now: f.clock.date + 1)
        let runtime = runtime(f, eligible: [first, second])
        let agent = try f.agent(harness: .claudeCode)
        f.factory.startRefusedUntil = f.clock.date + 300

        runtime.start(agent: agent, repository: f.repository)

        XCTAssertEqual(f.factory.processes.map(\.launch.profileOverride), [nil, first.id, second.id])
        XCTAssertEqual(runtime.snapshot(for: agent.id).failure, .authenticationRequired)
    }

    func testSignInFailureWithoutOptedInAlternativesStillPauses() throws {
        let f = try fixture()
        _ = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Private")
        let runtime = runtime(f, eligible: [])
        let agent = try f.agent(harness: .claudeCode)
        runtime.start(agent: agent, repository: f.repository)

        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)

        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertEqual(runtime.snapshot(for: agent.id).failure, .authenticationRequired)
    }

    func testEligibleProfilesAreTriedBeforeTheOrderedHarnessFallbacks() throws {
        let f = try fixture()
        let backup = try f.repository.harnessProfiles.create(provider: .codex, named: "Backup")
        let other = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Other")
        let runtime = runtime(f, eligible: [backup, other])
        runtime.harnesses.setFallbacks([.claudeCode])
        runtime.harnesses.setFallback(on: true)
        let agent = try f.agent(harness: .codex)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, backup.id)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, HarnessProfileStore.defaultID(.claudeCode))
        XCTAssertEqual(f.factory.processes.count, 3)
    }

    func testUnmarkedProfilesAndOtherHarnessesAreNeverUsedForLocalRetries() throws {
        let f = try fixture()
        _ = try f.repository.harnessProfiles.create(provider: .codex, named: "Private")
        let other = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Other")
        let runtime = runtime(f, eligible: [other])
        let agent = try f.agent(harness: .codex)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertEqual(runtime.snapshot(for: agent.id).failure, .usageLimit)
    }

    func testOptedOutExhaustedAndDeletedProfilesAreSkipped() throws {
        let f = try fixture()
        let optedOut = try f.repository.harnessProfiles.create(provider: .codex, named: "Opted Out")
        let exhausted = try f.repository.harnessProfiles.create(provider: .codex, named: "Exhausted")
        let deleted = try f.repository.harnessProfiles.create(provider: .codex, named: "Deleted")
        let available = try f.repository.harnessProfiles.create(provider: .codex, named: "Available")
        let runtime = runtime(f, eligible: [optedOut, exhausted, deleted, available])
        runtime.harnesses.setUsageRetries(.init(provider: .codex, profile: optedOut.id), on: false)
        try f.repository.harnessProfiles.delete(deleted)
        runtime.subscriptionUsage.record(SubscriptionUsage(windows: [SubscriptionUsageWindow(id: "primary", minutes: 300,
            usedPercent: 100, resetsAt: f.clock.date.addingTimeInterval(3600))], updatedAt: f.clock.date),
            provider: .codex, profile: exhausted.id)
        let agent = try f.agent(harness: .codex)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, available.id)
    }

    func testLocalRetryReturnsToTheSavedLoginAfterUsageResets() throws {
        let f = try fixture()
        let backup = try f.repository.harnessProfiles.create(provider: .codex, named: "Backup")
        let runtime = runtime(f, eligible: [backup])
        let agent = try f.agent(harness: .codex)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit,
            usageResetsAt: f.clock.date.addingTimeInterval(60))
        try XCTUnwrap(f.factory.processes.last).canReceiveHeartbeat = true
        f.clock.date += 31 * 60
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertNil(f.factory.processes.last?.launch.profileOverride)
        XCTAssertNil(runtime.runningHarness(for: agent.id))
    }

    func testIdleBotReturnsToAnEligibleProfileWhileItsSavedClaudeLoginIsStillOut() throws {
        let f = try fixture()
        let first = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "First", now: f.clock.date)
        let second = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Second", now: f.clock.date + 1)
        let runtime = runtime(f, eligible: [first, second])
        runtime.harnesses.setFallbacks([.codex])
        runtime.harnesses.setFallback(on: true)
        var agent = try f.agent(harness: .claudeCode)
        agent.modelIdentifier = "opus"
        let start = f.clock.date
        runtime.start(agent: agent, repository: f.repository)
        for hours in [18, 8, 1] {
            try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit,
                usageResetsAt: start.addingTimeInterval(Double(hours) * 3600))
        }
        let codex = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(codex.launch.provider, .codex)
        f.clock.date = start.addingTimeInterval(3601)
        codex.canReceiveHeartbeat = false
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertTrue(f.factory.processes.last === codex)
        codex.canReceiveHeartbeat = true
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, second.id)
        XCTAssertEqual(f.factory.processes.last?.configuration.modelIdentifier, "opus")
        XCTAssertNotNil(runtime.usageReturns(.claudeCode))

        f.clock.date = start.addingTimeInterval(18 * 3600 + 1)
        try XCTUnwrap(f.factory.processes.last).canReceiveHeartbeat = true
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertNil(runtime.harnessFallbacks[agent.id])
    }

    func testSigningBackIntoARetryProfileWhileOnCodexMakesItAvailableAtIdle() throws {
        let f = try fixture()
        let spare = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
        let runtime = runtime(f, eligible: [spare])
        runtime.harnesses.setFallbacks([.codex])
        runtime.harnesses.setFallback(on: true)
        let agent = try f.agent(harness: .claudeCode)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date + 86400)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        let codex = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(codex.launch.provider, .codex)
        codex.canReceiveHeartbeat = false
        runtime.retryAfterSignIn(provider: .claudeCode, profile: spare.id, agents: [agent], repository: f.repository)
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertTrue(f.factory.processes.last === codex)
        codex.canReceiveHeartbeat = true
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, spare.id)
    }

    func testIdleBotRechecksARefusedProfileAfterCooldownAndHonorsOptOut() throws {
        let f = try fixture()
        let spare = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
        let target = HarnessFallbackTarget(provider: .claudeCode, profile: spare.id)
        let runtime = runtime(f, eligible: [spare])
        runtime.harnesses.setFallbacks([.codex])
        runtime.harnesses.setFallback(on: true)
        let agent = try f.agent(harness: .claudeCode)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit, usageResetsAt: f.clock.date + 86400)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        let codex = try XCTUnwrap(f.factory.processes.last)
        codex.canReceiveHeartbeat = true
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertTrue(f.factory.processes.last === codex)
        f.clock.date += 3601
        runtime.harnesses.setUsageRetries(target, on: false)
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertTrue(f.factory.processes.last === codex)
        runtime.harnesses.setUsageRetries(target, on: true)
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, spare.id)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        try XCTUnwrap(f.factory.processes.last).canReceiveHeartbeat = true
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
    }

    func testRetryUsesAProfileOnlyWhenAllOfItsReportedUsageWindowsPermitIt() throws {
        // Times are seconds from the check. A reset at zero has already happened.
        let cases: [(String, Double, Int, Double, Int, Int?)] = [
            ("both have room", 99, 60, 84, 3600, nil),
            ("short limit full", 100, 60, 84, 3600, 60),
            ("weekly limit full", 17, 60, 100, 3600, 3600),
            ("both full", 100, 60, 100, 3600, 3600),
            ("short limit has just reset", 100, 0, 84, 3600, nil)
        ]
        for (reason, short, shortReset, weekly, weeklyReset, wait) in cases {
            let f = try fixture(), now = f.clock.date
            let spare = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
            let runtime = runtime(f, eligible: [spare])
            runtime.harnesses.setFallbacks([.codex])
            runtime.harnesses.setFallback(on: true)
            runtime.subscriptionUsage.record(.init(windows: [
                .init(id: "session", minutes: 300, usedPercent: short, resetsAt: now + Double(shortReset)),
                .init(id: "week", minutes: 10080, usedPercent: weekly, resetsAt: now + Double(weeklyReset))
            ], updatedAt: now), provider: .claudeCode, profile: spare.id)
            XCTAssertEqual(runtime.usageReturns(.claudeCode, profile: spare.id), wait.map { now + Double($0) }, reason)
            let agent = try f.agent(harness: .claudeCode)
            runtime.start(agent: agent, repository: f.repository)
            try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
            let launch = try XCTUnwrap(f.factory.processes.last).launch
            XCTAssertEqual(launch.provider, wait == nil ? .claudeCode : .codex, reason)
            XCTAssertEqual(launch.profileOverride, wait == nil ? spare.id : HarnessProfileStore.defaultID(.codex), reason)
        }
    }

    func testRefusedProfileCanReturnAtTheHostDeadlineButOnlyFromIdle() throws {
        let f = try fixture()
        let spare = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Spare")
        let runtime = runtime(f, eligible: [spare])
        runtime.harnesses.setFallbacks([.codex])
        runtime.harnesses.setFallback(on: true)
        let agent = try f.agent(harness: .claudeCode)
        let now = f.clock.date, deadline = now + 7200
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit, usageResetsAt: now + 86400)
        let claude = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(claude.launch.profileOverride, spare.id)
        claude.transition(.failed, failure: .authenticationRequired, signInRefusedUntil: deadline)
        let codex = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(codex.launch.provider, .codex)
        codex.canReceiveHeartbeat = true
        f.clock.date = deadline - 1
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertTrue(f.factory.processes.last === codex, "The host still refuses this login")
        f.clock.date = deadline
        codex.canReceiveHeartbeat = false
        codex.transition(.working)
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertTrue(f.factory.processes.last === codex, "A recovered login must not interrupt a turn")
        codex.transition(.ready)
        codex.canReceiveHeartbeat = true
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, spare.id)
        XCTAssertEqual(f.factory.processes.count, 4)
    }

    func testSigningBackIntoTheSavedLoginReturnsAtIdle() throws {
        let f = try fixture()
        let runtime = runtime(f, eligible: [])
        runtime.harnesses.setFallbacks([.codex])
        runtime.harnesses.setFallback(on: true)
        let agent = try f.agent(harness: .claudeCode)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .authenticationRequired)
        try XCTUnwrap(f.factory.processes.last).canReceiveHeartbeat = true
        runtime.retryAfterSignIn(provider: .claudeCode, profile: nil, agents: [agent], repository: f.repository)
        runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
        XCTAssertNil(runtime.harnessFallbacks[agent.id])
    }

    func testDefaultLoginCanBeExplicitlyAllowedForLocalRetries() throws {
        let f = try fixture()
        let work = try f.repository.harnessProfiles.create(provider: .codex, named: "Work")
        let runtime = runtime(f, eligible: [HarnessProfileStore.defaultRecord(.codex)])
        let agent = try f.agent(harness: .codex)
        try f.repository.updateAgentHarnessProfile(agent, profile: work.id)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, HarnessProfileStore.defaultID(.codex))
    }

    func testEveryOptedInProfileOnTheSameHarnessIsUsedBeforeTheFallbackList() throws {
        let f = try fixture()
        // A second apart, as profiles are kept in the order made to the second.
        let made = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "First", now: made)
        _ = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Unticked", now: made + 1)
        let second = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Second", now: made + 2)
        let runtime = runtime(f, eligible: [first, second])
        runtime.harnesses.setFallbacks([.codex])
        runtime.harnesses.setFallback(on: true)
        let agent = try f.agent(harness: .claudeCode)
        runtime.start(agent: agent, repository: f.repository)
        var launches: [HarnessProvider?] = [], profiles: [UUID?] = []
        for _ in 0..<3 {
            try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
            launches.append(f.factory.processes.last?.launch.provider)
            profiles.append(f.factory.processes.last?.launch.profileOverride)
        }
        XCTAssertEqual(launches, [.claudeCode, .claudeCode, .codex])
        XCTAssertEqual(profiles, [first.id, second.id, HarnessProfileStore.defaultID(.codex)])
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.count, 4)
        XCTAssertEqual(runtime.snapshot(for: agent.id).failure, .usageLimit)
    }

    func testAFallbackHarnessUsesItsOwnOptedInProfilesBeforeGivingUp() throws {
        let f = try fixture()
        let spare = try f.repository.harnessProfiles.create(provider: .codex, named: "Spare")
        let runtime = runtime(f, eligible: [spare])
        runtime.harnesses.setFallbacks([.codex])
        runtime.harnesses.setFallback(on: true)
        let agent = try f.agent(harness: .claudeCode)
        runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, HarnessProfileStore.defaultID(.codex))
        try XCTUnwrap(f.factory.processes.last).transition(.failed, failure: .usageLimit)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
        XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, spare.id)
        XCTAssertEqual(f.factory.processes.count, 3)
    }
}
