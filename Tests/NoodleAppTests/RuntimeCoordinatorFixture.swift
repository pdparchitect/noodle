// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleRuntime

@MainActor final class RuntimeProcessFixture: AgentRuntimeProcess {
    let launch: AgentRuntimeLaunch
    var configuration: AgentRecord { launch.agent }
    var snapshot: AgentRuntimeSnapshot
    var isAlive = false
    var hasInterruptedWork = false
    var canReceiveHeartbeat = false
    var automaticallyStops = true
    var starts = 0
    var stops = 0
    var heartbeats = 0
    var wakes = 0
    var organizes = 0
    var notifications: [Bool] = []
    var voiceCallRequests: [VoiceCallRequest] = []
    var voiceCallTexts: [String] = []
    var voiceCallEnds = 0
    var voiceCallEvents: (@MainActor (VoiceCallEvent) -> Void)?
    /// Stop asked the harness to cancel its turn this many times; one that cannot is restarted at once.
    var cancels = 0
    var cancelsTurns = true
    private(set) var stopCompletions: [(Bool) -> Void] = []
    func cancelTurn() -> Bool { cancels += 1; return cancelsTurns }

    init(_ launch: AgentRuntimeLaunch) {
        self.launch = launch
        snapshot = .init(agentID: launch.agent.id, phase: .offline, detail: "Fixture")
    }
    func transition(_ phase: AgentRuntimePhase, detail: String = "Fixture", failure: AgentRuntimeFailure? = nil,
                    reconnectingSince: Date? = nil, usageResetsAt: Date? = nil, signInRefusedUntil: Date? = nil) {
        snapshot.phase = phase
        snapshot.detail = detail
        snapshot.failure = failure
        snapshot.reconnectingSince = reconnectingSince
        snapshot.usageResetsAt = usageResetsAt
        snapshot.signInRefusedUntil = signInRefusedUntil
        launch.onSnapshot(snapshot)
    }
    /// A start that fails before the runtime is ever ready, as a harness refusing its login while it starts does.
    var startFailure: AgentRuntimeFailure?
    /// A start the host refuses, until then, because the harness already refused the login.
    var startRefusedUntil: Date?
    func start() {
        starts += 1
        if let startRefusedUntil {
            transition(.starting)
            transition(.failed, failure: .authenticationRequired, signInRefusedUntil: startRefusedUntil)
            return
        }
        guard let startFailure else { isAlive = true; transition(.ready); return }
        transition(.starting)
        transition(.failed, failure: startFailure)
    }
    func stop(completion: @escaping (Bool) -> Void) {
        stops += 1
        stopCompletions.append(completion)
        if automaticallyStops { finishStop(true) }
    }
    func finishStop(_ success: Bool) {
        if success { isAlive = false; transition(.offline) }
        let pending = stopCompletions
        stopCompletions = []
        pending.forEach { $0(success) }
    }
    func crash(needsRecovery: Bool = false) {
        isAlive = false
        launch.onUnexpectedTermination(self, "Fixture exited", needsRecovery)
    }
    @discardableResult func notify(immediately: Bool) -> UUID {
        notifications.append(immediately)
        return UUID()
    }
    func promoteNotification(_ id: UUID) { XCTFail("Explicit delivery should not need a classifier") }
    func heartbeat() { heartbeats += 1; launch.onHeartbeat() }
    func wake() { wakes += 1; launch.onHeartbeat() }
    func organize() { organizes += 1 }
    /// The cutoffs it was asked to clean up sessions before; false while it is busy and declines.
    var sessionCleanups: [Date] = []
    var cleansUpSessions = true
    func cleanUpSessions(before cutoff: Date, completion: @escaping @MainActor () -> Void) -> Bool {
        guard cleansUpSessions else { return false }
        sessionCleanups.append(cutoff)
        completion()
        return true
    }
    func startVoiceCall(_ request: VoiceCallRequest, events: @escaping @MainActor (VoiceCallEvent) -> Void) throws {
        voiceCallRequests.append(request)
        voiceCallEvents = events
    }
    func sendToVoiceCall(_ text: String) { voiceCallTexts.append(text) }
    func endVoiceCall() { voiceCallEnds += 1 }
}

@MainActor final class RuntimeFactoryFixture {
    var processes: [RuntimeProcessFixture] = []
    var startFailure: AgentRuntimeFailure?
    var startRefusedUntil: Date?
    func make(_ launch: AgentRuntimeLaunch) -> any AgentRuntimeProcess {
        let process = RuntimeProcessFixture(launch)
        process.startFailure = startFailure
        process.startRefusedUntil = startRefusedUntil
        processes.append(process)
        return process
    }
}

@MainActor final class RuntimeCoordinatorFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-runtime-\(UUID())").resolvingSymlinksInPath()
    let suite = "Noodle.RuntimeCoordinatorTests.\(UUID())"
    let defaults: UserDefaults
    let repository: WorkspaceRepository
    let discovery: HarnessDiscovery
    let factory = RuntimeFactoryFixture()
    let clock = RuntimeClockFixture()
    let runtime: AgentRuntimeCoordinator
    /// Harnesses started briefly outside a bot's runtime, such as to clean up its sessions, newest last.
    var wires: [HarnessWire] = []
    /// Set to make starting a harness outside a bot's runtime fail.
    var connectFailure: Error?

    init(inspectHost: @escaping @MainActor (HarnessProvider) async throws -> HarnessHostInspection = { try await HarnessHostInspection.load($0) }) throws {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(MessageDeliveryMode.queue.rawValue, forKey: MessageDeliveryMode.defaultsKey)
        // Off in the apps until turned on outside them; on here so tests can grant it.
        defaults.set(true, forKey: AgentAccessConfiguration.unrestrictedAccessKey)
        repository = WorkspaceRepository(rootURL: root.appendingPathComponent("library"))
        try repository.prepare()
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for path in ["bin/codex", "bin/claude", ".grok/bin/grok", ".opencode/bin/opencode"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 99\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        discovery = HarnessDiscovery(homeDirectory: root, applicationsDirectory: root,
            executableSearchDirectories: [bin], applicationBundleURL: root, environment: [:])
        let factory = factory, clock = clock
        var connect: (@MainActor () throws -> any HarnessRuntimeConnection)!
        runtime = AgentRuntimeCoordinator(discovery: discovery, defaults: defaults,
            makeProcess: { factory.make($0) }, connectHarness: { _, _ in try connect() },
            inspectHost: inspectHost, sleep: { try await clock.sleep($0) }, now: { clock.date })
        connect = { [unowned self] in
            if let connectFailure { throw connectFailure }
            let wire = HarnessWire()
            wires.append(wire)
            return wire
        }
    }
    func agent(_ name: String = "Fixture bot", harness: HarnessProvider? = .codex) throws -> AgentRecord {
        try repository.createAgent(named: name, harnessIdentifier: harness?.rawValue).agent
    }
    @discardableResult func start(_ agent: AgentRecord) throws -> RuntimeProcessFixture {
        runtime.start(agent: agent, repository: repository)
        return try XCTUnwrap(factory.processes.last { $0.configuration.id == agent.id })
    }
    func cleanUp() {
        runtime.stopAll()
        clock.releaseAll()
        for process in factory.processes { process.finishStop(true) }
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

/// Suspensions finish only when released, even if cancelled, to model late callbacks.
@MainActor final class RuntimeClockFixture {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    var waits: [(Duration, RoutingGate<Void>)] = []
    func sleep(_ duration: Duration) async throws {
        let gate = RoutingGate<Void>()
        waits.append((duration, gate))
        try await gate.value()
    }
    func next(_ duration: Duration, after index: Int = 0) async throws -> RoutingGate<Void> {
        try await waitUntil { self.waits.dropFirst(index).contains { $0.0 == duration } }
        return waits.dropFirst(index).first { $0.0 == duration }!.1
    }
    func releaseAll() { waits.forEach { $0.1.resolve(.failure(CancellationError())) } }
    func waitUntil(timeout: Duration = .seconds(2), _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Runtime transition did not complete")
                throw CancellationError()
            }
            await Task.yield()
        }
    }
}
