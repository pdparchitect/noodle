// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
@testable import NoodleRuntime
import XCTest

/// Harness transitions run on controlled processes and clocks, with no harness, account or network.
@MainActor final class HarnessTransitionTests: XCTestCase {
    @MainActor final class Clock {
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        var waits: [(Duration, CheckedContinuation<Void, Error>)] = []
        var onSleep: ((Duration) -> Void)?
        func sleep(_ duration: Duration) async throws {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation {
                waits.append((duration, $0))
                onSleep?(duration)
            }
        }
        func resume(_ duration: Duration) throws {
            let index = try XCTUnwrap(waits.firstIndex { $0.0 == duration })
            waits.remove(at: index).1.resume()
        }
        func release() { let pending = waits; waits = []; pending.forEach { $0.1.resume(throwing: CancellationError()) } }
    }
    @MainActor final class Process: AgentRuntimeProcess {
        let launch: AgentRuntimeLaunch
        var configuration: AgentRecord { launch.agent }
        var snapshot: AgentRuntimeSnapshot
        var isAlive = false
        var hasInterruptedWork = false
        var canReceiveHeartbeat = false
        var delaysStop = false
        var hasExited = false
        var stops = 0
        var stopReplies: [(Bool) -> Void] = []
        init(_ launch: AgentRuntimeLaunch) {
            self.launch = launch
            snapshot = .init(agentID: launch.agent.id, phase: .offline, detail: "Fixture")
        }
        func start() { isAlive = true; snapshot.phase = .ready; launch.onSnapshot(snapshot) }
        func fail(_ failure: AgentRuntimeFailure, reset: Date? = nil) {
            snapshot.phase = .failed; snapshot.failure = failure; snapshot.usageResetsAt = reset
            launch.onSnapshot(snapshot)
        }
        func stop(completion: @escaping (Bool) -> Void) {
            stops += 1
            stopReplies.append(completion)
            if !delaysStop { finishStop(true) }
        }
        func finishStop(_ success: Bool) {
            if success { isAlive = false; hasExited = true }
            let replies = stopReplies; stopReplies = []; replies.forEach { $0(success) }
        }
        var notifications = 0
        func notify(immediately: Bool) -> UUID { notifications += 1; return UUID() }
        func promoteNotification(_ id: UUID) {}
        var heartbeats = 0
        func heartbeat() { heartbeats += 1 }
        var wakes = 0
        func wake() { wakes += 1 }
        func organize() {}
    }
    @MainActor final class Factory {
        var processes: [Process] = []
        var onLaunch: (() -> Void)?
        func make(_ launch: AgentRuntimeLaunch) -> any AgentRuntimeProcess {
            let process = Process(launch); processes.append(process); onLaunch?(); return process
        }
    }
    @MainActor final class Fixture {
        let root: URL
        let clock: Clock, factory = Factory()
        let defaults: UserDefaults
        let suite = "Noodle.HarnessTransitionTests.\(UUID())"
        let runtime: AgentRuntimeCoordinator
        let repository: WorkspaceRepository
        let agent: AgentRecord
        /// `earlier` is one this continues after a restart, with its bots and time but none of its preferences; what the
        /// runtime must remember is in a file, as on a server, if `remembers`.
        init(allowExtended: Bool = false, after earlier: Fixture? = nil, remembers: Bool = false) throws {
            root = earlier?.root ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            clock = earlier?.clock ?? Clock()
            defaults = UserDefaults(suiteName: suite)!
            defaults.set(allowExtended, forKey: AgentAccessConfiguration.unrestrictedAccessKey)
            repository = WorkspaceRepository(rootURL: root)
            try repository.prepare()
            agent = try earlier?.agent ?? repository.createAgent(named: "James", harnessIdentifier: HarnessProvider.codex.rawValue).agent
            let selection = HarnessSelection()
            selection.setFallbacks([.claudeCode]); selection.setFallback(on: true)
            let factory = factory, clock = clock
            runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [.codex: CommandLine.arguments[0], .claudeCode: CommandLine.arguments[0], .openCode: CommandLine.arguments[0]]),
                defaults: defaults, memory: remembers ? RuntimeMemory(file: root.appendingPathComponent("runtime-memory.json")) : nil,
                harnesses: selection, makeProcess: { factory.make($0) },
                inspectHost: { _ in throw CancellationError() }, sleep: { try await clock.sleep($0) }, now: { clock.date })
        }
        func start() throws -> Process {
            runtime.start(agent: agent, repository: repository)
            return try XCTUnwrap(factory.processes.last)
        }
        func cleanUp() {
            runtime.stopAll(); clock.release(); factory.processes.forEach { $0.finishStop(true) }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }
    private func fixture(allowExtended: Bool = false) throws -> Fixture {
        let f = try Fixture(allowExtended: allowExtended)
        addTeardownBlock { @MainActor in f.cleanUp() }
        return f
    }

    /// A suspended bot whose harness last failed on its sign-in reads as suspended, in its own conversation and in a
    /// group, and offers Unsuspend, not Sign In: suspending it was the person's choice, and a sign-in would not bring it back.
    func testASuspendedBotWithAFailedSignInOffersUnsuspend() throws {
        let f = try fixture()
        f.runtime.harnesses.setFallback(on: false)
        try f.start().fail(.authenticationRequired)
        let agent = try f.repository.setAgentSuspended(until: AgentRecord.indefinitely, agentID: f.agent.id)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .authenticationRequired)
        for kind in [ConversationKind.direct, .group] {
            let conversation = BotConversation(displayName: agent.displayName, kind: kind, participantIDs: [agent.id])
            let pause = try XCTUnwrap(ConversationPause.of(conversation, participants: [agent], runtime: f.runtime,
                                                           waitsForKick: { _ in true }, canUnsuspend: { _ in true }))
            XCTAssertEqual(pause.tone, .suspended)
            XCTAssertEqual(pause.action, .unsuspend(agent))
        }
    }

    func testASuspendedBotWhoseRuntimeCouldNotStopStillSaysSo() throws {
        let f = try fixture(), process = try f.start()
        process.delaysStop = true
        let agent = try f.repository.setAgentSuspended(until: AgentRecord.indefinitely, agentID: f.agent.id)
        f.runtime.hold(AgentRecord.suspensions(of: [agent]), for: .suspension)
        process.finishStop(false)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).phase, .failed)
        for kind in [ConversationKind.direct, .group] {
            let conversation = BotConversation(displayName: agent.displayName, kind: kind, participantIDs: [agent.id])
            let pause = try XCTUnwrap(ConversationPause.of(conversation, participants: [agent], runtime: f.runtime,
                                                           waitsForKick: { _ in true }, canUnsuspend: { _ in true }))
            // Its process may still run: the pause says so, as it did before suspended sign-ins were left out.
            XCTAssertEqual(pause.detail, "The previous runtime could not be stopped. Use Kick to retry.")
            XCTAssertEqual(pause.action, .unsuspend(agent))
        }
    }

    func testPausedFallbackRetriesAfterItsOwnQuotaResets() throws {
        let f = try fixture(), start = f.clock.date
        try f.start().fail(.usageLimit, reset: start.addingTimeInterval(3 * 3600))
        let fallback = try XCTUnwrap(f.factory.processes.last)
        fallback.fail(.usageLimit, reset: start.addingTimeInterval(10 * 60))
        XCTAssertEqual(f.factory.processes.count, 2)
        f.clock.date = start.addingTimeInterval(11 * 60)
        f.runtime.reconcile(agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 3, "The fallback has usage again; the bot must not wait three hours for the primary")
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .claudeCode)
    }

    func testStoppedHostRejectsStartsAndDeliveriesUntilStartAll() throws {
        let f = try fixture()
        _ = try f.start()
        f.runtime.stopAll()
        f.runtime.notify([f.agent], repository: f.repository)
        f.runtime.start(agent: f.agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .offline)
        f.runtime.startAll(agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .ready)
    }

    func testHeldBotFinishesItsTurnWithoutReceivingAnotherNotification() throws {
        let f = try fixture(), process = try f.start()
        process.snapshot.phase = .working
        process.launch.onSnapshot(process.snapshot)
        f.runtime.hold([f.agent.id: "Budget reached"], for: .budget)
        f.runtime.notify([f.agent], repository: f.repository, interrupting: [f.agent.id])
        XCTAssertEqual(process.notifications, 0)
        XCTAssertEqual(process.stops, 0)
        process.snapshot.phase = .ready
        process.launch.onSnapshot(process.snapshot)
        XCTAssertEqual(process.stops, 1)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .offline)
    }

    func testReleasingAHoldWaitsForConfirmedStopEvenWhenDeliveryArrives() throws {
        for stopped in [true, false] {
            let f = try fixture(), old = try f.start()
            old.delaysStop = true
            old.hasInterruptedWork = true
            f.runtime.hold([f.agent.id: "Budget reached"], for: .budget)
            XCTAssertEqual(f.runtime.hold([:], for: .budget), [f.agent.id])
            f.runtime.start(agent: f.agent, repository: f.repository)
            f.runtime.notify([f.agent], repository: f.repository)
            XCTAssertEqual(f.factory.processes.count, 1)
            old.finishStop(stopped)
            if !stopped {
                f.runtime.reconcile(agents: [f.agent], repository: f.repository, immediately: true)
                XCTAssertEqual(f.factory.processes.count, 1)
                XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .failed)
                _ = f.runtime.kick(agent: f.agent, repository: f.repository)
                old.finishStop(true)
            }
            XCTAssertEqual(f.factory.processes.count, 2)
            XCTAssertTrue(try XCTUnwrap(f.factory.processes.last).launch.recoverInterruptedWork)
        }
    }

    func testHostRelaunchWaitsForExitIncludingAnAlreadyPendingRestart() throws {
        for restarting in [false, true] {
            let f = try fixture(), old = try f.start()
            old.delaysStop = true
            if restarting { f.runtime.restart(agent: f.agent, repository: f.repository) }
            f.runtime.stopAll()
            f.runtime.startAll(agents: [f.agent], repository: f.repository)
            XCTAssertEqual(f.factory.processes.count, 1)
            old.finishStop(true)
            XCTAssertEqual(f.factory.processes.count, 2)
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .ready)
        }
    }

    func testStoppingAndImmediatelyStartingABotWaitsForItsOldProcess() throws {
        let f = try fixture(), old = try f.start()
        old.delaysStop = true
        f.runtime.stop(agentID: f.agent.id, revokeAccess: false)
        f.runtime.start(agent: f.agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertTrue(old.hasExited)
    }

    func testTerminationAfterAReportedFailureKeepsThePauseAndAllowsExplicitRetry() throws {
        for failure in [AgentRuntimeFailure.safetyStop, .authenticationRequired, .usageLimit, .missingSession("thread")] {
            let f = try fixture()
            f.runtime.harnesses.setFallback(on: false)
            let old = try f.start()
            old.fail(failure)
            old.isAlive = false
            old.launch.onUnexpectedTermination(old, "exited", false)
            f.runtime.reconcile(agents: [f.agent], repository: f.repository, immediately: true)
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).failure, failure)
            XCTAssertEqual(f.factory.processes.count, 1)
            let retry = try XCTUnwrap(f.runtime.kick(agent: f.agent, repository: f.repository))
            f.runtime.confirmKick(retry, repository: f.repository)
            XCTAssertEqual(f.factory.processes.count, 2)
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .ready)
        }
    }

    func testCrashedFallbackKeepsSavedModelWhenSwitchingBackToAnotherLogin() async throws {
        let f = try fixture()
        var agent = f.agent
        agent.modelIdentifier = "saved-model"
        agent.reasoningEffort = "high"
        f.runtime.start(agent: agent, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).fail(.usageLimit)
        let fallback = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(fallback.launch.provider, .claudeCode)
        let recovered = expectation(description: "fallback relaunched after its crash")
        f.factory.onLaunch = { recovered.fulfill() }
        let sleeping = expectation(description: "crash retry scheduled")
        f.clock.onSleep = { if $0 == .seconds(1) { sleeping.fulfill() } }
        fallback.isAlive = false
        fallback.launch.onUnexpectedTermination(fallback, "exited", true)
        await fulfillment(of: [sleeping], timeout: 3)
        try f.clock.resume(.seconds(1))
        await fulfillment(of: [recovered], timeout: 3)
        f.factory.onLaunch = nil
        let retry = try XCTUnwrap(f.factory.processes.last)
        XCTAssertTrue(retry.launch.recoverInterruptedWork)
        let profile = try f.repository.harnessProfiles.create(provider: .codex, named: "Spare")
        f.runtime.harnesses.setFallbackTargets([.init(provider: .codex, profile: profile.id)])
        retry.fail(.authenticationRequired)
        let next = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(next.launch.provider, .codex)
        XCTAssertEqual(next.launch.profileOverride, profile.id)
        XCTAssertEqual(next.configuration, agent)
    }

    func testIncompleteUsageReadingKeepsBotPausedUntilItsReset() throws {
        for used in [nil, 20.0] as [Double?] {
            let f = try fixture(), start = f.clock.date
            f.runtime.harnesses.setFallback(on: false)
            try f.start().fail(.usageLimit, reset: start + 3600)
            f.clock.date = start + 600
            let window = SubscriptionUsageWindow(id: "weekly", minutes: 10080, usedPercent: used,
                resetsAt: used == nil ? start + 7200 : start + 300)
            f.runtime.subscriptionUsage.record(.init(windows: [window], updatedAt: f.clock.date), provider: .codex, profile: nil)
            f.runtime.reconcile(agents: [f.agent], repository: f.repository)
            XCTAssertEqual(f.factory.processes.count, 1)
            f.clock.date = start + 3600
            f.runtime.reconcile(agents: [f.agent], repository: f.repository)
            XCTAssertEqual(f.factory.processes.count, 2)
        }
    }

    /// A bot paused on `limit` whose login `signedIn` answers for, counting how often it is asked.
    @MainActor private final class Login {
        var signedIn: Bool? = true
        var asked = 0
    }
    private func pausedOnUsage(reset: TimeInterval = 3 * 86_400) throws -> (Fixture, Login, Process) {
        let f = try fixture(), login = Login()
        f.runtime.harnesses.setFallback(on: false)
        f.runtime.checkSignIn = { _ in login.asked += 1; return login.signedIn }
        let process = try f.start()
        process.fail(.usageLimit, reset: f.clock.date + reset)
        return (f, login, process)
    }
    private func reconcile(_ f: Fixture, _ agents: [AgentRecord]? = nil, after seconds: TimeInterval = 0) async {
        f.clock.date += seconds
        f.runtime.reconcile(agents: agents ?? [f.agent], repository: f.repository)
        for _ in 0..<20 { await Task.yield() }
    }

    /// Nobody gets usage back on a login that is signed out, so the pause says what the person can do about it.
    func testSignedOutDuringAUsagePauseAsksForASignIn() async throws {
        let (f, login, process) = try pausedOnUsage()
        var announced: [UUID] = []
        f.runtime.onSignInRequired = { announced.append($0) }
        let limit = f.runtime.snapshot(for: f.agent.id)
        await reconcile(f)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id), limit, "Signed in: it waits for its usage")
        login.signedIn = nil
        await reconcile(f, after: 11 * 60)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id), limit, "No answer changes nothing")
        login.signedIn = false
        await reconcile(f, after: 11 * 60)
        let paused = f.runtime.snapshot(for: f.agent.id)
        XCTAssertEqual(paused.failure, .authenticationRequired)
        XCTAssertEqual(paused.pauseSummary, "Paused: sign-in needed")
        XCTAssertEqual(announced, [f.agent.id])
        XCTAssertNotNil(f.runtime.signInRequest(agent: f.agent))
        f.runtime.refresh(agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id), paused, "Reading the bots again keeps the reason")
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertTrue(f.factory.processes.last === process, "No turn and no start is spent on asking")
    }

    func testSigningInDuringAUsagePauseReturnsToTheLimitUntilItsReset() async throws {
        for inSettings in [true, false] {
            let (f, login, _) = try pausedOnUsage()
            var paused = 0, signIns = 0
            f.runtime.onPaused = { _ in paused += 1 }
            f.runtime.onSignInRequired = { _ in signIns += 1 }
            let limit = f.runtime.snapshot(for: f.agent.id)
            login.signedIn = false
            await reconcile(f)
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).failure, .authenticationRequired)
            login.signedIn = true
            if inSettings {
                f.runtime.retryAfterSignIn(provider: .codex, profile: nil, agents: [f.agent], repository: f.repository)
            } else { await reconcile(f, after: 3 * 60) }
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id), limit, "Its usage is not back, and it says when it will be")
            XCTAssertEqual(f.factory.processes.count, 1)
            XCTAssertEqual(paused, 0, "The limit was announced when it paused")
            login.signedIn = false
            await reconcile(f, after: 11 * 60)
            XCTAssertEqual(signIns, 2, "Signed out once more, the person is told once more")
            login.signedIn = true
            await reconcile(f, after: 3 * 60)
            await reconcile(f, after: 3 * 86_400)
            XCTAssertEqual(f.factory.processes.count, 2)
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .ready)
        }
    }

    func testSigningInOnceTheUsageIsBackStartsTheBot() async throws {
        for inSettings in [true, false] {
            let (f, login, _) = try pausedOnUsage(reset: 3600)
            login.signedIn = false
            await reconcile(f)
            await reconcile(f, after: 2 * 3600)
            XCTAssertEqual(f.factory.processes.count, 1, "Its usage is back, but it is still signed out")
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).failure, .authenticationRequired)
            login.signedIn = true
            if inSettings {
                f.runtime.retryAfterSignIn(provider: .codex, profile: nil, agents: [f.agent], repository: f.repository)
            } else { await reconcile(f, after: 3 * 60) }
            XCTAssertEqual(f.factory.processes.count, 2)
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .ready)
        }
    }

    /// Asking runs the harness's own command, so bots that share a login share the answer.
    func testBotsPausedOnOneLoginAskAboutItOnceInAWhile() async throws {
        let (f, login, _) = try pausedOnUsage()
        let other = try f.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        f.runtime.start(agent: other, repository: f.repository)
        try XCTUnwrap(f.factory.processes.last).fail(.usageLimit, reset: f.clock.date + 86_400)
        for _ in 1...5 { await reconcile(f, [f.agent, other], after: 60) }
        XCTAssertEqual(login.asked, 1)
        login.signedIn = false
        await reconcile(f, [f.agent, other], after: 10 * 60)
        XCTAssertEqual(login.asked, 2)
        for agent in [f.agent, other] {
            XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .authenticationRequired)
        }
    }

    /// With both logins signed out, either sign-in lets the bot go on.
    func testSigningInToTheFallbackStillContinuesABotWhoseOwnLoginIsSignedOutToo() async throws {
        let f = try fixture()
        f.runtime.checkSignIn = { _ in false }
        try f.start().fail(.usageLimit, reset: f.clock.date + 86_400)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).pauseSummary, "Paused: Claude Code needs sign-in · usage limit reached")
        await reconcile(f)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).pauseSummary, "Paused: sign-in needed")
        f.runtime.checkSignIn = { $0.provider == .claudeCode }
        f.runtime.retryAfterSignIn(provider: .claudeCode, profile: nil, agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
    }

    /// Claude Code 2.1's own words for a login that ended, none of which is the plan's limit.
    func testClaudeWordsForAnEndedLoginAreASignInFailure() {
        for text in ["OAuth token revoked", "OAuth token has been revoked", "OAuth access token has been revoked", "Login expired",
                     "API Error: 401 Invalid authentication credentials"] {
            XCTAssertTrue(ClaudeProtocol.isAuthenticationFailure(text), text)
            XCTAssertFalse(ClaudeProtocol.isUsageLimit(text), text)
        }
        XCTAssertFalse(ClaudeProtocol.isAuthenticationFailure(
            "You've hit your limit. For additional usage, run /login to switch to an API usage-billed account."))
    }

    /// Passes the time, then lets whatever that started finish: until `processes` have had `wakes` in all, or for a moment
    /// where nothing more is expected.
    private func reviewTasks(_ f: Fixture, after seconds: TimeInterval, until wakes: Int = 0, of processes: Process...) async throws {
        f.clock.date += seconds
        f.runtime.checkTaskReviews(repository: f.repository)
        // Tasks and wakes are read and written off the main thread, which takes longer on a busy machine.
        for step in 0..<500 {
            try await Task.sleep(for: .milliseconds(10))
            f.runtime.checkWakes(repository: f.repository)
            if step >= 15, processes.reduce(0, { $0 + $1.wakes }) >= wakes { break }
        }
    }
    private func idleBot(_ f: Fixture) async throws -> Process {
        let process = try f.start()
        process.canReceiveHeartbeat = true
        try await reviewTasks(f, after: 0)
        return process
    }

    func testAnIdleBotReviewsItsOldTasksAtMostOnceADay() async throws {
        let f = try fixture(), process = try await idleBot(f), id = f.agent.id, made = f.clock.date
        f.runtime.configureHeartbeats(enabled: false)
        let old = try f.repository.addTask(agentID: id, title: "Find a venue", now: made)
        let kept = try f.repository.addTask(agentID: id, title: "Watch the build", now: made)
        try await reviewTasks(f, after: 86_400)
        XCTAssertEqual(process.wakes, 0, "Nothing is old yet, so no turn is spent")
        let fresh = try f.repository.addTask(agentID: id, title: "Book the train", now: f.clock.date)
        try await reviewTasks(f, after: 86_400, until: 1, of: process)
        XCTAssertEqual(process.wakes, 1)
        let notes = try f.repository.listWakes(agentID: id).due.map(\.note)
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("- \(old.id): Find a venue (open, unchanged for 2 days)"), notes[0])
        XCTAssertTrue(notes[0].contains(kept.id.uuidString))
        XCTAssertFalse(notes[0].contains(fresh.id.uuidString))
        _ = try f.repository.updateTask(agentID: id, id: old.id, state: .dropped, now: f.clock.date)
        for _ in 1...4 { try await reviewTasks(f, after: 5 * 3600) }
        XCTAssertEqual(process.wakes, 1, "One review a day")
        try await reviewTasks(f, after: 5 * 3600, until: 2, of: process)
        XCTAssertEqual(process.wakes, 2)
        let second = try XCTUnwrap(f.repository.listWakes(agentID: id).due.first?.note)
        XCTAssertTrue(second.contains(fresh.id.uuidString))
        XCTAssertFalse(second.contains(kept.id.uuidString), "Looked at and kept, it waits as long as an old one again")
        try await reviewTasks(f, after: 86_400, until: 3, of: process)
        XCTAssertTrue(try XCTUnwrap(f.repository.listWakes(agentID: id).due.first?.note).contains(kept.id.uuidString))
    }

    /// A server without preferences keeps when each bot had its last heartbeat: a restart brings a quiet bot none before it
    /// is due, and neither does applying the same settings again, as a server does at each start.
    func testARestartBringsNoHeartbeatBeforeItIsDue() throws {
        func started(after earlier: Fixture?, minutes: Int = 60) throws -> (Fixture, Process) {
            let f = try Fixture(after: earlier, remembers: true)
            addTeardownBlock { @MainActor in f.cleanUp() }
            f.runtime.configureHeartbeats(enabled: true, intervalMinutes: minutes)
            // As at a start: what nothing was kept of counts from its last message, here long ago.
            f.runtime.seedHeartbeatActivity(for: f.agent.id, at: f.clock.date - 86_400)
            let process = try f.start()
            process.canReceiveHeartbeat = true
            return (f, process)
        }
        func beats(_ f: Fixture, _ process: Process, after minutes: Double) -> Int {
            f.clock.date += minutes * 60
            f.runtime.checkHeartbeats()
            return process.heartbeats
        }
        func stop(_ f: Fixture, _ process: Process) { f.runtime.stopAll(); process.finishStop(true) }

        let (first, one) = try started(after: nil)
        XCTAssertEqual(beats(first, one, after: 0), 1, "Quiet for a day")
        stop(first, one)
        let (second, two) = try started(after: first)
        XCTAssertEqual(beats(second, two, after: 20), 0)
        stop(second, two)
        let (third, three) = try started(after: second)
        XCTAssertEqual(beats(third, three, after: 39), 0)
        XCTAssertEqual(beats(third, three, after: 1), 1, "An hour after the last one, whatever the restarts")
        stop(third, three)
        let (fourth, four) = try started(after: third, minutes: 30)
        XCTAssertEqual(beats(fourth, four, after: 29), 0, "A new interval counts from when it was set")
        XCTAssertEqual(beats(fourth, four, after: 1), 1)
    }

    /// What a server remembers is written together a moment after the first change, and at once when it stops. It names each
    /// login, so only the server's account can read it.
    func testWhatAServerRemembersIsWrittenTogetherAndForItsAccountOnly() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID()).json"), id = UUID()
        defer { try? FileManager.default.removeItem(at: file) }
        func exists() -> Bool { FileManager.default.fileExists(atPath: file.path) }
        let memory = RuntimeMemory(file: file), then = Date(timeIntervalSince1970: 1_800_000_000)
        memory.set([id: then], for: "a")
        memory.set([id: then + 1], for: "b")
        memory.set(Data([1]), for: "c")
        XCTAssertFalse(exists(), "Not for each change")
        for _ in 0..<500 where !exists() { try await Task.sleep(for: .milliseconds(10)) }
        let again = RuntimeMemory(file: file)
        XCTAssertEqual(again.dates("a"), [id: then])
        XCTAssertEqual(again.dates("b"), [id: then + 1])
        XCTAssertEqual(again.data("c"), Data([1]))
        #if !os(Windows)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o077, 0)
        #endif

        try FileManager.default.removeItem(at: file)
        memory.set([id: then], for: "a")
        memory.writeNow()
        XCTAssertFalse(exists(), "Nothing has changed")
        memory.set([id: then + 2], for: "a")
        memory.writeNow()
        XCTAssertEqual(RuntimeMemory(file: file).dates("a"), [id: then + 2], "At once when it stops")
    }

    /// Nor does a server forget after a restart that a login is used up: the bot stays on its fallback.
    func testARestartKeepsABotOnItsFallback() throws {
        let f = try Fixture(remembers: true)
        addTeardownBlock { @MainActor in f.cleanUp() }
        let process = try f.start()
        process.fail(.usageLimit, reset: f.clock.date + 86_400)
        process.finishStop(true)
        XCTAssertEqual(f.runtime.runningHarness(for: f.agent.id), .claudeCode)
        f.runtime.stopAll(); f.factory.processes.last?.finishStop(true)
        let again = try Fixture(after: f, remembers: true)
        addTeardownBlock { @MainActor in again.cleanUp() }
        _ = try again.start()
        XCTAssertEqual(again.runtime.runningHarness(for: f.agent.id), .claudeCode)
        again.clock.date += 2 * 86_400
        let later = try Fixture(after: again, remembers: true)
        addTeardownBlock { @MainActor in later.cleanUp() }
        XCTAssertNil(later.runtime.runningHarness(for: f.agent.id), "Its own login has usage again")
    }

    /// A server that restarts often must not spend a turn on the same tasks each time.
    func testARestartBringsNoSecondReviewTheSameDay() async throws {
        let f = try fixture(), process = try await idleBot(f)
        _ = try f.repository.addTask(agentID: f.agent.id, title: "Find a venue", now: f.clock.date)
        try await reviewTasks(f, after: 2 * 86_400, until: 1, of: process)
        XCTAssertEqual(process.wakes, 1)
        XCTAssertEqual(try f.repository.listWakes(agentID: f.agent.id).due.count, 1, "Read, or the note would come again")
        f.runtime.stopAll(); process.finishStop(true)

        let again = try Fixture(after: f)
        addTeardownBlock { @MainActor in again.cleanUp() }
        let next = try await idleBot(again)
        for _ in 1...3 { try await reviewTasks(again, after: 3600) }
        XCTAssertEqual(next.wakes, 0)
        try await reviewTasks(again, after: 2 * 86_400, until: 1, of: next)
        XCTAssertEqual(next.wakes, 1, "Due again once as old as before")
    }

    func testABusyBotAndOneTurnedOffGetNoReview() async throws {
        let f = try fixture(), process = try await idleBot(f)
        _ = try f.repository.addTask(agentID: f.agent.id, title: "Find a venue", now: f.clock.date)
        f.runtime.configureTaskReviews(everyDays: 0)
        try await reviewTasks(f, after: 3 * 86_400)
        XCTAssertEqual(process.wakes, 0)
        f.runtime.configureTaskReviews(everyDays: 1)
        process.canReceiveHeartbeat = false
        try await reviewTasks(f, after: 600)
        XCTAssertEqual(process.wakes, 0)
        process.snapshot.phase = .working; process.launch.onSnapshot(process.snapshot)
        process.snapshot.phase = .ready; process.launch.onSnapshot(process.snapshot)
        process.canReceiveHeartbeat = true
        try await reviewTasks(f, after: 600)
        XCTAssertEqual(process.wakes, 0, "It answered someone ten minutes ago")
        try await reviewTasks(f, after: 1800, until: 1, of: process)
        XCTAssertEqual(process.wakes, 1)
    }

    func testBotsReviewTheirTasksOneAtATime() async throws {
        let f = try fixture(), first = try await idleBot(f)
        let other = try f.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        f.runtime.start(agent: other, repository: f.repository)
        let second = try XCTUnwrap(f.factory.processes.last)
        second.canReceiveHeartbeat = true
        for id in [f.agent.id, other.id] { _ = try f.repository.addTask(agentID: id, title: "Find a venue", now: f.clock.date) }
        try await reviewTasks(f, after: 2 * 86_400, until: 1, of: first, second)
        XCTAssertEqual(first.wakes + second.wakes, 1)
        try await reviewTasks(f, after: 60, until: 1, of: first, second)
        XCTAssertEqual(first.wakes + second.wakes, 1)
        try await reviewTasks(f, after: 5 * 60, until: 2, of: first, second)
        XCTAssertEqual([first.wakes, second.wakes], [1, 1])
    }

    func testAReviewSaysWhomATaskWaitsFor() throws {
        let f = try fixture(), id = f.agent.id, made = f.clock.date
        let ada = try f.repository.createAgent(named: "Ada").agent, bob = try f.repository.createAgent(named: "Bob").agent
        for (title, author) in [("Pick a date", .user), ("Ask Ada", .agent(ada.id)), ("Ask Bob", .agent(bob.id))] as [(String, MessageAuthor)] {
            let task = try f.repository.addTask(agentID: id, title: title, now: made)
            _ = try f.repository.updateTask(agentID: id, id: task.id, state: .waiting, waitingOn: author, now: made)
        }
        _ = try f.repository.setAgentArchived(true, agentID: bob.id)
        let review = try XCTUnwrap(f.repository.taskReview(of: [ada.id, id], reviewed: [:], now: made + 5 * 86_400))
        XCTAssertEqual(review.agentID, id, "Ada has no tasks")
        XCTAssertEqual(review.taskIDs.count, 3)
        XCTAssertTrue(review.note.contains("Pick a date (waiting on your user, unchanged for 5 days)"), review.note)
        XCTAssertTrue(review.note.contains("Ask Ada (waiting on Ada, unchanged for 5 days)"))
        XCTAssertTrue(review.note.contains("Ask Bob (waiting on Bob, who is archived, unchanged for 5 days)"))
        XCTAssertNil(f.repository.taskReview(of: [id], reviewed: Dictionary(uniqueKeysWithValues: review.taskIDs.map { ($0, made + 4 * 86_400) }),
                                             now: made + 5 * 86_400))
    }

    func testPrimaryReturnDoesNotOverrideAPausedSafetyStop() throws {
        let f = try fixture(), start = f.clock.date
        try f.start().fail(.usageLimit, reset: start.addingTimeInterval(60))
        try XCTUnwrap(f.factory.processes.last).fail(.safetyStop)
        f.clock.date = start.addingTimeInterval(31 * 60)
        f.runtime.reconcile(agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2, "A safety stop must still wait for the person when primary usage returns")
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).failure, .safetyStop)
    }

    func testNewSessionDoesNotDeleteStateUntilTheOldHarnessHasStopped() throws {
        let f = try fixture(), old = try f.start()
        let state = f.repository.storage(for: f.agent.id).sessionState(provider: .codex, extendedAccess: false)
        try Data("saved session".utf8).write(to: state)
        try Data("unfinished work".utf8).write(to: state.appendingPathExtension("unfinished"))
        old.delaysStop = true
        f.runtime.startNewSession(agent: f.agent, repository: f.repository)
        old.finishStop(false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.path), "A failed stop must preserve the session of the still-running harness")
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.appendingPathExtension("unfinished").path))
    }

    func testKickAfterAFailedStopStillStartsTheRequestedNewSession() throws {
        let f = try fixture(), old = try f.start()
        let state = f.repository.storage(for: f.agent.id).sessionState(provider: .codex, extendedAccess: false)
        let unfinished = state.appendingPathExtension("unfinished")
        try Data("saved session".utf8).write(to: state)
        try Data("unfinished work".utf8).write(to: unfinished)
        old.delaysStop = true

        f.runtime.startNewSession(agent: f.agent, repository: f.repository)
        old.finishStop(false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unfinished.path))
        XCTAssertEqual(f.factory.processes.count, 1)

        _ = f.runtime.kick(agent: f.agent, repository: f.repository)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unfinished.path))
    }

    func testTheLatestEditWinsWhileTheOldHarnessIsStopping() throws {
        let f = try fixture(), old = try f.start()
        old.delaysStop = true
        var first = f.agent; first.modelIdentifier = "first-choice"
        f.runtime.restart(agent: first, repository: f.repository)
        var latest = f.agent; latest.modelIdentifier = "latest-choice"
        f.runtime.restart(agent: latest, repository: f.repository)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.last?.configuration.modelIdentifier, "latest-choice")
    }

    func testLostConnectionWaitsForThePreviousProcessToExit() async throws {
        let f = try fixture(), old = try f.start()
        // The transport is gone; the child itself has not exited and stop is still pending.
        old.isAlive = false; old.delaysStop = true
        let replacement = expectation(description: "replacement constructed")
        f.factory.onLaunch = {
            XCTAssertTrue(old.hasExited, "A replacement was started before the old process confirmed exit")
            replacement.fulfill()
        }
        f.runtime.reconcile(agents: [f.agent], repository: f.repository, immediately: true)
        XCTAssertTrue(f.runtime.changingAccess.contains(f.agent.id), "Keep the bot in transition until shutdown is confirmed")
        f.runtime.start(agent: f.agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1)
        old.finishStop(true)
        await fulfillment(of: [replacement], timeout: 3)
        XCTAssertEqual(f.factory.processes.count, 2)
    }
    func testPrimaryReturnPreservesMissingSessionAndRecoveryPauses() throws {
        for failure in [AgentRuntimeFailure.missingSession("missing"), .recoveryFailed] {
            let f = try fixture(), start = f.clock.date
            try f.start().fail(.usageLimit, reset: start.addingTimeInterval(60))
            try XCTUnwrap(f.factory.processes.last).fail(failure)
            f.clock.date = start.addingTimeInterval(31 * 60)
            f.runtime.reconcile(agents: [f.agent], repository: f.repository)
            XCTAssertEqual(f.factory.processes.count, 2)
            XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).failure, failure)
        }
    }

    func testFailedConnectionStopBlocksDirectAndSupervisedRestartsUntilKick() throws {
        let f = try fixture(), old = try f.start()
        old.isAlive = false; old.delaysStop = true
        old.hasInterruptedWork = true
        f.runtime.reconcile(agents: [f.agent], repository: f.repository, immediately: true)
        f.runtime.reconcile(agents: [f.agent], repository: f.repository, immediately: true)
        XCTAssertEqual(old.stops, 1)
        old.finishStop(false)
        f.runtime.start(agent: f.agent, repository: f.repository)
        f.runtime.reconcile(agents: [f.agent], repository: f.repository, immediately: true)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertEqual(f.runtime.snapshot(for: f.agent.id).phase, .failed)
        XCTAssertNil(f.runtime.kick(agent: f.agent, repository: f.repository))
        XCTAssertEqual(old.stops, 2)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertTrue(try XCTUnwrap(f.factory.processes.last).launch.recoverInterruptedWork)
    }

    func testLostConnectionsKeepIncreasingTheirRestartDelay() async throws {
        let f = try fixture()
        var process = try f.start()
        for seconds in [1, 2, 4] {
            let waiting = expectation(description: "backoff \(seconds)")
            f.clock.onSleep = { if $0 == .seconds(seconds) { waiting.fulfill() } }
            process.isAlive = false
            f.runtime.reconcile(agents: [f.agent], repository: f.repository)
            await fulfillment(of: [waiting], timeout: 3)
            let launched = expectation(description: "replacement after backoff")
            f.factory.onLaunch = { launched.fulfill() }
            try f.clock.resume(.seconds(seconds))
            await fulfillment(of: [launched], timeout: 3)
            f.factory.onLaunch = nil
            process = try XCTUnwrap(f.factory.processes.last)
        }
    }

    func testSuccessfulNewSessionClearsOnlyTheSelectedSessionAfterStop() throws {
        let f = try fixture(), old = try f.start()
        let storage = f.repository.storage(for: f.agent.id)
        let state = storage.sessionState(provider: .codex, extendedAccess: false)
        let other = storage.sessionState(provider: .codex, extendedAccess: true)
        for url in [state, state.appendingPathExtension("unfinished"), other] {
            try Data("saved state".utf8).write(to: url)
        }
        old.delaysStop = true
        f.runtime.startNewSession(agent: f.agent, repository: f.repository)
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.appendingPathExtension("unfinished").path))
        old.finishStop(true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.appendingPathExtension("unfinished").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertEqual(f.factory.processes.count, 2)
    }

    func testQueuedEditsKeepTheNewSessionRequest() throws {
        let f = try fixture(), old = try f.start()
        let state = f.repository.storage(for: f.agent.id).sessionState(provider: .codex, extendedAccess: false)
        try Data("saved state".utf8).write(to: state)
        old.delaysStop = true
        f.runtime.restart(agent: f.agent, repository: f.repository)
        var updated = f.agent; updated.modelIdentifier = "new-model"
        f.runtime.restart(agent: updated, repository: f.repository, resetThread: true)
        updated.modelIdentifier = "latest-model"
        f.runtime.restart(agent: updated, repository: f.repository)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.configuration.modelIdentifier, "latest-model")
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path))
    }

    func testAnEditDuringAccessChangeStartsWithTheLatestConfiguration() throws {
        let f = try fixture(allowExtended: true), old = try f.start()
        old.delaysStop = true
        f.runtime.setExtendedAccess(true, agent: f.agent, repository: f.repository)
        var latest = f.agent; latest.modelIdentifier = "latest-model"
        f.runtime.restart(agent: latest, repository: f.repository)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        let replacement = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(replacement.configuration.modelIdentifier, "latest-model")
        XCTAssertTrue(replacement.launch.extendedAccess)
        XCTAssertEqual(old.stops, 1)
    }

    func testStoppingOrRemovingTheBotCancelsQueuedEdits() throws {
        for action in ["stop", "shutdown", "remove"] {
            let f = try fixture(), old = try f.start()
            old.delaysStop = true
            f.runtime.restart(agent: f.agent, repository: f.repository)
            var latest = f.agent; latest.modelIdentifier = "do-not-start"
            f.runtime.restart(agent: latest, repository: f.repository)
            switch action {
            case "stop": f.runtime.stop(agentID: f.agent.id)
            case "shutdown": f.runtime.stopAll()
            default: f.runtime.refresh(agents: [], repository: f.repository)
            }
            old.finishStop(true)
            XCTAssertEqual(f.factory.processes.count, 1, action)
            XCTAssertFalse(f.runtime.changingAccess.contains(f.agent.id))
        }
    }

    func testActivityFollowsOnlyTheRunningProcessAndItsReportedModel() throws {
        let f = try fixture()
        let login = try f.repository.harnessProfiles.create(provider: .claudeCode, named: "Work")
        f.runtime.harnesses.setFallbackTargets([.init(provider: .claudeCode, profile: login.id)])
        var agent = f.agent
        agent.modelIdentifier = "chosen"
        f.runtime.start(agent: agent, repository: f.repository)
        let first = try XCTUnwrap(f.factory.processes.last)
        let log = f.runtime.activity.log(for: agent.id)
        XCTAssertEqual(log.activityTitle, "Codex")
        XCTAssertNil(log.modelID)
        first.launch.onModel("reported", nil)
        XCTAssertEqual(log.activityTitle, "Codex · reported")
        first.launch.onModel("next", "capacity")
        let revision = log.revision
        first.launch.onModel("next", "capacity")
        XCTAssertEqual(log.revision, revision)
        XCTAssertEqual(log.entries.last?.title, "Codex switched from reported to next (capacity)")
        first.fail(.usageLimit)
        let fallback = try XCTUnwrap(f.factory.processes.last)
        XCTAssertEqual(log.activityTitle, "Claude Code · Work (temporary)")
        XCTAssertNil(log.modelID)
        fallback.launch.onModel("opus", nil)
        first.launch.onModel("late", nil)
        XCTAssertEqual(log.activityTitle, "Claude Code · opus · Work (temporary)")
        XCTAssertEqual(log.header(forOwner: false).activityTitle, "Claude Code · opus")
        XCTAssertNil(log.header(forOwner: false).fallbackLogin)
        _ = f.runtime.kick(agent: agent, repository: f.repository)
        XCTAssertEqual(log.activityTitle, "Codex")
        XCTAssertNil(log.modelID)
        XCTAssertNil(log.fallbackLogin)
        f.runtime.stop(agentID: agent.id)
        fallback.launch.onModel("stale", nil)
        XCTAssertNil(log.activityTitle)
        XCTAssertNil(log.modelID)
    }

    func testActivityUsesModelDisplayNameAndMirrorsACompleteHeader() {
        let log = ActivityLog()
        log.start(.codex)
        log.report(model: "model-id", displayName: "Friendly name", reason: nil)
        log.record(AgentRuntimeSnapshot(agentID: UUID(), phase: .ready, detail: "Codex ready"))
        XCTAssertEqual(log.activityTitle, "Codex · Friendly name")
        XCTAssertEqual(log.modelID, "model-id")
        XCTAssertEqual(log.entries.last?.title, "Codex ready · Friendly name")
        let mirror = ActivityLog()
        mirror.show(activityTitle: log.activityTitle, modelID: log.modelID, fallbackLogin: nil)
        XCTAssertEqual(mirror.activityTitle, log.activityTitle)
        mirror.show(activityTitle: nil, modelID: nil, fallbackLogin: nil)
        XCTAssertNil(mirror.activityTitle)
        XCTAssertNil(mirror.modelID)
    }

    func testPausedProcessKeepsItsRetryStateButHasNoRunningModel() throws {
        let f = try fixture()
        f.runtime.harnesses.setFallback(on: false)
        let process = try f.start(), log = f.runtime.activity.log(for: f.agent.id)
        process.launch.onModel("model", nil)
        process.fail(.usageLimit)
        XCTAssertNil(log.activityTitle)
        XCTAssertNil(log.modelID)
    }

    func testMuseAndAntigravityUseOnlyExplicitModelReports() {
        XCTAssertNil(MuseAgentProcess.reportedModel(["status": "accepted"]))
        XCTAssertEqual(MuseAgentProcess.reportedModel(["model": ["modelId": "muse-spark"]]), "muse-spark")
        XCTAssertNil(AntigravityAgentProcess.reportedModel(initialization: ["init": ["cwd": "/w"]]))
        XCTAssertEqual(AntigravityAgentProcess.reportedModel(initialization: ["init": ["model": "flash"]]), "flash")
    }

    func testClaudeInitAndMessageAliasesDoNotLogModelChangesAcrossTurns() throws {
        let model = "claude-opus-5-6"
        for alias in [model + "[1m]", "eu.anthropic." + model, "us.anthropic." + model + "[1m]"] {
            let log = ActivityLog()
            log.start(.claudeCode)
            log.record(AgentRuntimeSnapshot(agentID: UUID(), phase: .ready, detail: "Claude Code ready"))
            func receive(_ message: [String: Any]) throws {
                let id = try XCTUnwrap(ClaudeAgentProcess.reportedModel(message))
                XCTAssertTrue(FxProtocol.validIdentifier(id))
                log.report(model: id, displayName: nil, reason: nil)
            }
            XCTAssertTrue(FxProtocol.validIdentifier(alias))
            for _ in 1...2 {
                try receive(["type": "system", "subtype": "init", "model": alias])
                XCTAssertEqual(log.modelID, model)
                try receive(["type": "assistant", "message": ["model": model]])
                XCTAssertEqual(log.activityTitle, "Claude Code · \(model)")
            }
            XCTAssertFalse(log.text.contains("switched from"))
            try receive(["type": "assistant", "message": ["model": "claude-sonnet-5-6"]])
            XCTAssertEqual(log.entries.filter { $0.title.contains("switched from") }.map(\.title),
                           ["Claude Code switched from \(model) to claude-sonnet-5-6"])
        }
    }

    func testClaudeModelReportsIgnoreSubagentsAndCumulativeUsage() {
        XCTAssertEqual(ClaudeAgentProcess.reportedModel(["type": "system", "subtype": "init", "model": "initial"]), "initial")
        XCTAssertEqual(ClaudeAgentProcess.reportedModel(["type": "stream_event", "event": [
            "type": "message_start", "message": ["model": "streamed"]]]), "streamed")
        var message: [String: Any] = ["type": "assistant", "message": ["model": "actual"]]
        XCTAssertEqual(ClaudeAgentProcess.reportedModel(message), "actual")
        message["parent_tool_use_id"] = "tool"
        XCTAssertNil(ClaudeAgentProcess.reportedModel(message))
        XCTAssertNil(ClaudeAgentProcess.reportedModel(["type": "result", "modelUsage": ["small": [:], "large": [:]]]))
    }

    func testQuotaRecoveryUsesTheFallbackProfilesOwnUsage() throws {
        for provider in [HarnessProvider.codex, .claudeCode] {
            let f = try fixture(), start = f.clock.date
            let profile = try f.repository.harnessProfiles.create(provider: provider, named: "Spare")
            f.runtime.harnesses.setFallbackTargets([HarnessFallbackTarget(provider: provider, profile: profile.id)])
            f.runtime.subscriptionUsage.record(SubscriptionUsage(windows: [SubscriptionUsageWindow(id: "limit", minutes: 300,
                usedPercent: 100, resetsAt: start.addingTimeInterval(3 * 3600))], updatedAt: start), provider: .codex, profile: nil)
            try f.start().fail(.usageLimit, reset: start.addingTimeInterval(3 * 3600))
            let fallback = try XCTUnwrap(f.factory.processes.last)
            XCTAssertEqual(fallback.launch.profileOverride, profile.id)
            fallback.fail(.usageLimit, reset: start.addingTimeInterval(10 * 60))
            f.clock.date = start.addingTimeInterval(11 * 60)
            f.runtime.reconcile(agents: [f.agent], repository: f.repository)
            XCTAssertEqual(f.factory.processes.count, 3)
            XCTAssertEqual(f.factory.processes.last?.launch.profileOverride, profile.id)
        }
    }

    func testWhenBothQuotasRecoverTheBotReturnsDirectlyToThePrimary() throws {
        let f = try fixture(), start = f.clock.date
        try f.start().fail(.usageLimit, reset: start.addingTimeInterval(60))
        try XCTUnwrap(f.factory.processes.last).fail(.usageLimit, reset: start.addingTimeInterval(10 * 60))
        f.clock.date = start.addingTimeInterval(31 * 60)
        f.runtime.reconcile(agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
        XCTAssertNil(f.runtime.runningHarness(for: f.agent.id))
    }

    func testAnEditDuringConfirmedSessionRecoveryKeepsRecoveryForTheSameHarness() throws {
        let f = try fixture()
        var agent = f.agent; agent.harnessIdentifier = HarnessProvider.openCode.rawValue
        f.runtime.start(agent: agent, repository: f.repository)
        let old = try XCTUnwrap(f.factory.processes.last)
        let state = f.repository.storage(for: agent.id).sessionState(provider: .openCode, extendedAccess: false)
        try ACPSessionState(sessionID: "missing-session").save(to: state)
        old.fail(.missingSession("missing-session"))
        old.delaysStop = true
        f.runtime.confirmKick(try XCTUnwrap(f.runtime.kick(agent: agent, repository: f.repository)), repository: f.repository)
        agent.modelIdentifier = "latest-model"
        f.runtime.restart(agent: agent, repository: f.repository)
        old.finishStop(true)
        let recovered = try JSONDecoder().decode(ACPSessionState.self, from: Data(contentsOf: state))
        XCTAssertNil(recovered.sessionID)
        XCTAssertTrue(recovered.needsHistoryRecovery)
        XCTAssertEqual(f.factory.processes.last?.configuration.modelIdentifier, "latest-model")
    }

    func testChangingHarnessDuringSessionRecoveryDoesNotApplyRecoveryToTheNewHarness() throws {
        let f = try fixture()
        var agent = f.agent; agent.harnessIdentifier = HarnessProvider.openCode.rawValue
        f.runtime.start(agent: agent, repository: f.repository)
        let old = try XCTUnwrap(f.factory.processes.last)
        let state = f.repository.storage(for: agent.id).sessionState(provider: .openCode, extendedAccess: false)
        try ACPSessionState(sessionID: "missing-session").save(to: state)
        old.fail(.missingSession("missing-session"))
        old.delaysStop = true
        f.runtime.confirmKick(try XCTUnwrap(f.runtime.kick(agent: agent, repository: f.repository)), repository: f.repository)
        f.runtime.restart(agent: f.agent, repository: f.repository)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertEqual(f.factory.processes.last?.launch.provider, .codex)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).phase, .ready)
    }

    func testAnExplicitEditCanReplaceThePendingReconnectPause() throws {
        let f = try fixture()
        _ = try f.start()
        // Two automatic recoveries are allowed; the third stops and waits for Kick.
        for _ in 0..<2 {
            let process = try XCTUnwrap(f.factory.processes.last)
            process.snapshot.phase = .working
            process.snapshot.reconnectingSince = f.clock.date.addingTimeInterval(-601)
            f.runtime.reconcile(agents: [f.agent], repository: f.repository)
        }
        let old = try XCTUnwrap(f.factory.processes.last)
        old.snapshot.phase = .working
        old.snapshot.reconnectingSince = f.clock.date.addingTimeInterval(-601)
        old.delaysStop = true
        f.runtime.reconcile(agents: [f.agent], repository: f.repository)
        var latest = f.agent; latest.modelIdentifier = "chosen-by-person"
        f.runtime.restart(agent: latest, repository: f.repository)
        old.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 4)
        XCTAssertEqual(f.factory.processes.last?.configuration.modelIdentifier, "chosen-by-person")
    }

    func testQueuedNewSessionReplacesPendingSessionRecovery() throws {
        let f = try fixture()
        var agent = f.agent; agent.harnessIdentifier = HarnessProvider.openCode.rawValue
        f.runtime.start(agent: agent, repository: f.repository)
        let old = try XCTUnwrap(f.factory.processes.last)
        let state = f.repository.storage(for: agent.id).sessionState(provider: .openCode, extendedAccess: false)
        try ACPSessionState(sessionID: "missing-session").save(to: state)
        old.fail(.missingSession("missing-session"))
        old.delaysStop = true
        f.runtime.confirmKick(try XCTUnwrap(f.runtime.kick(agent: agent, repository: f.repository)), repository: f.repository)
        f.runtime.startNewSession(agent: agent, repository: f.repository)
        old.finishStop(true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path))
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).phase, .ready)
    }

    // The launch synchronizes every bot's workspace; the start that follows does it again only where that may have
    // missed something. Whether a start synchronized shows in the AGENTS.md it writes, removed beforehand.
    private func instructions(of agent: AgentRecord, in f: Fixture) -> URL {
        f.repository.directory(for: agent).appendingPathComponent("AGENTS.md")
    }
    private func removeInstructions(of agents: [AgentRecord], in f: Fixture) throws {
        for agent in agents { try FileManager.default.removeItem(at: instructions(of: agent, in: f)) }
    }
    private func synchronized(_ agent: AgentRecord, in f: Fixture) -> Bool {
        FileManager.default.fileExists(atPath: instructions(of: agent, in: f).path)
    }

    func testABotSynchronizedAtLaunchIsNotSynchronizedAgainWhenItFirstStarts() throws {
        let f = try fixture()
        try f.runtime.synchronizeWorkspaces(of: [f.agent], repository: f.repository)
        try removeInstructions(of: [f.agent], in: f)
        f.runtime.startAll(agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertFalse(synchronized(f.agent, in: f))
    }

    func testARestartSynchronizesTheBotAgain() throws {
        let f = try fixture()
        try f.runtime.synchronizeWorkspaces(of: [f.agent], repository: f.repository)
        f.runtime.startAll(agents: [f.agent], repository: f.repository)
        try removeInstructions(of: [f.agent], in: f)
        f.runtime.restart(agent: f.agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertTrue(synchronized(f.agent, in: f))
    }

    func testABotMadeAfterTheLaunchIsSynchronizedWhenItStarts() throws {
        let f = try fixture()
        try f.runtime.synchronizeWorkspaces(of: [f.agent], repository: f.repository)
        let made = try f.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        try removeInstructions(of: [f.agent, made], in: f)
        f.runtime.startAll(agents: [f.agent, made], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertFalse(synchronized(f.agent, in: f))
        XCTAssertTrue(synchronized(made, in: f))
    }

    /// Its backstory is not in its record, so the record alone would not show the change.
    func testABotEditedAfterTheLaunchIsSynchronizedWhenItStarts() throws {
        let f = try fixture()
        try f.runtime.synchronizeWorkspaces(of: [f.agent], repository: f.repository)
        try f.repository.updateAgentBackstory(f.agent, backstory: "Ports Noodle to Windows.")
        try removeInstructions(of: [f.agent], in: f)
        f.runtime.startAll(agents: [f.agent], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertTrue(synchronized(f.agent, in: f))
        XCTAssertTrue(try String(contentsOf: instructions(of: f.agent, in: f), encoding: .utf8).contains("Ports Noodle to Windows."))
    }

    /// The launch stops at the first bot it cannot synchronize; that bot and those after it are left to their start.
    func testABotTheLaunchCouldNotSynchronizeIsSynchronizedWhenItStarts() throws {
        let f = try fixture()
        let failing = try f.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        let after = try f.repository.createAgent(named: "Alan", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        let workspace = f.repository.directory(for: failing), away = workspace.appendingPathExtension("away")
        try FileManager.default.moveItem(at: workspace, to: away)
        XCTAssertThrowsError(try f.runtime.synchronizeWorkspaces(of: [f.agent, failing, after], repository: f.repository))
        try FileManager.default.moveItem(at: away, to: workspace)
        try removeInstructions(of: [f.agent, failing, after], in: f)
        f.runtime.startAll(agents: [f.agent, failing, after], repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertFalse(synchronized(f.agent, in: f))
        XCTAssertTrue(synchronized(failing, in: f))
        XCTAssertTrue(synchronized(after, in: f))
    }

}
