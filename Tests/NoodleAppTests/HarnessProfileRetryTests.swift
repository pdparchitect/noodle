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
