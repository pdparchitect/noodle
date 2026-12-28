// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
@testable import NoodleRuntime
import XCTest

/// Each bot's heartbeat and access are in its agent.json: what the file says is what the bot runs with, from its next
/// start, and a copied folder brings them along. Nothing set is the safe default.
@MainActor final class BotSettingsTests: XCTestCase {
    @MainActor final class StandInProcess: AgentRuntimeProcess {
        let launch: AgentRuntimeLaunch
        var configuration: AgentRecord { launch.agent }
        var snapshot: AgentRuntimeSnapshot
        var isAlive = false
        var hasInterruptedWork = false
        var canReceiveHeartbeat = false
        init(_ launch: AgentRuntimeLaunch) { self.launch = launch; snapshot = .init(agentID: launch.agent.id, phase: .offline, detail: "") }
        func start() { isAlive = true; snapshot.phase = .ready; launch.onSnapshot(snapshot) }
        func stop(completion: @escaping (Bool) -> Void) { isAlive = false; completion(true) }
        func notify(immediately: Bool) -> UUID { UUID() }
        func promoteNotification(_ id: UUID) {}
        func heartbeat() {}
        func wake() {}
        func organize() {}
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("bot-settings-\(UUID().uuidString)")
    private var suite = "bot-settings-\(UUID().uuidString)"

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private func world(allowExtended: Bool = false) throws -> (AgentRuntimeCoordinator, WorkspaceRepository, AgentRecord, UserDefaults) {
        let bin = root.appendingPathComponent("bin/codex")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        if allowExtended { defaults.set(true, forKey: AgentAccessConfiguration.unrestrictedAccessKey) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("data"))
        try repository.prepare()
        let bot = try repository.createAgent(named: "Alfred", harnessIdentifier: "codex").agent
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [.codex: bin.path]), defaults: defaults,
                                              makeProcess: { StandInProcess($0) }, inspectHost: { _ in throw CancellationError() })
        return (runtime, repository, bot, defaults)
    }

    private func agentJSON(_ repository: WorkspaceRepository, _ bot: AgentRecord) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: repository.storage(for: bot.id).configuration)) as? [String: Any])
    }

    func testNothingSetIsTheSafeDefaultAndIsNotWritten() throws {
        let (runtime, repository, bot, _) = try world()
        runtime.start(agent: bot, repository: repository)
        XCTAssertNil(try agentJSON(repository, bot)["settings"])
        XCTAssertTrue(runtime.heartbeatConfiguration.isEnabled(for: bot.id))
        XCTAssertFalse(runtime.accessConfiguration.isExtended(for: bot))
    }

    func testTurningAHeartbeatOffIsKeptInTheBotsAgentJSON() throws {
        let (runtime, repository, bot, defaults) = try world()
        runtime.setHeartbeatEnabled(false, for: bot.id, repository: repository)
        XCTAssertEqual((try agentJSON(repository, bot)["settings"] as? [String: Any])?["heartbeat"] as? Bool, false)
        XCTAssertNil(defaults.object(forKey: "Noodle.heartbeat.disabledAgents"), "Not in the host's preferences")

        runtime.setHeartbeatEnabled(true, for: bot.id, repository: repository)
        XCTAssertNil(try agentJSON(repository, bot)["settings"], "Back to the default, nothing is written")
    }

    /// A file copied in, or edited by hand, is what the bot runs with from its next start.
    func testWhatTheFileSaysIsWhatTheBotRunsWith() throws {
        let (runtime, repository, bot, _) = try world(allowExtended: true)
        try repository.updateBotSettings(agentID: bot.id) { $0.heartbeat = false; $0.extendedAccess = true }
        runtime.start(agent: bot, repository: repository)
        XCTAssertFalse(runtime.heartbeatConfiguration.isEnabled(for: bot.id))
        XCTAssertTrue(runtime.accessConfiguration.isExtended(for: bot))
    }

    /// Extended access in the file counts only where the host allows extended access at all.
    func testExtendedAccessInTheFileNeedsTheHostToAllowIt() throws {
        let (runtime, repository, bot, _) = try world(allowExtended: false)
        try repository.updateBotSettings(agentID: bot.id) { $0.extendedAccess = true }
        runtime.start(agent: bot, repository: repository)
        XCTAssertFalse(runtime.accessConfiguration.isExtended(for: bot))
        XCTAssertTrue(runtime.accessConfiguration.isGranted(for: bot), "Granted in the file, held back by the host")
    }

    /// Settings shows a bot that is archived, or not started yet, as its agent.json says.
    func testReloadingTakesEveryBotsSettingsFromItsAgentJSONWithoutStartingIt() throws {
        let (runtime, repository, bot, _) = try world(allowExtended: true)
        try repository.updateBotSettings(agentID: bot.id) { $0.heartbeat = false; $0.extendedAccess = true; $0.accountApps = ["codex"] }
        runtime.archivedAgentIDs = [bot.id]
        runtime.reloadAccess(agents: [bot], repository: repository)
        XCTAssertFalse(runtime.heartbeatConfiguration.isEnabled(for: bot.id))
        XCTAssertTrue(runtime.accessConfiguration.isExtended(for: bot))
        XCTAssertTrue(runtime.accessConfiguration.appsEnabled(for: bot))
        XCTAssertNotEqual(runtime.snapshot(for: bot.id).phase, .ready, "Not started")

        try repository.updateBotSettings(agentID: bot.id) { $0 = BotSettings() }
        runtime.reloadAccess(agents: [bot], repository: repository)
        XCTAssertTrue(runtime.heartbeatConfiguration.isEnabled(for: bot.id))
        XCTAssertFalse(runtime.accessConfiguration.isGranted(for: bot))
        XCTAssertFalse(runtime.accessConfiguration.appsEnabled(for: bot))
    }

    /// TODO(0.102.0, Hub 0.65.0): remove with AgentRuntimeCoordinator.moveBotSettings. Milestone: Noodle 0.101.0, Hub 0.64.0.
    func testABotWhoseAgentJSONCannotBeWrittenKeepsItsSettingsToMoveLater() throws {
        let (runtime, repository, bot, defaults) = try world(allowExtended: true)
        let other = try repository.createAgent(named: "Bertie", harnessIdentifier: "codex").agent
        defaults.set([bot.id.uuidString, other.id.uuidString], forKey: "Noodle.access.autonomousAgents")
        defaults.set([bot.id.uuidString: ["codex"], other.id.uuidString: ["codex"]], forKey: "Noodle.access.accountApps")
        defaults.set([bot.id.uuidString, other.id.uuidString], forKey: "Noodle.heartbeat.disabledAgents")
        let file = repository.storage(for: other.id).configuration, saved = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        runtime.moveBotSettings(agents: [bot, other], repository: repository)
        runtime.loadBotSettings(bot.id, repository: repository)

        XCTAssertEqual(try repository.loadBotSettings(agentID: bot.id), BotSettings(heartbeat: false, extendedAccess: true, accountApps: ["codex"]))
        XCTAssertEqual(defaults.stringArray(forKey: "Noodle.access.autonomousAgents"), [other.id.uuidString], "Only what was not moved is kept")
        XCTAssertEqual(defaults.dictionary(forKey: "Noodle.access.accountApps") as? [String: [String]], [other.id.uuidString: ["codex"]])
        XCTAssertEqual(defaults.stringArray(forKey: "Noodle.heartbeat.disabledAgents"), [other.id.uuidString])

        // A change made since is not undone by the next move.
        runtime.setHeartbeatEnabled(true, for: bot.id, repository: repository)
        try saved.write(to: file)
        runtime.moveBotSettings(agents: [bot, other], repository: repository)
        XCTAssertEqual(try repository.loadBotSettings(agentID: bot.id), BotSettings(extendedAccess: true, accountApps: ["codex"]))
        XCTAssertEqual(try repository.loadBotSettings(agentID: other.id), BotSettings(heartbeat: false, extendedAccess: true, accountApps: ["codex"]))
        for key in ["Noodle.access.autonomousAgents", "Noodle.access.accountApps", "Noodle.heartbeat.disabledAgents"] {
            XCTAssertNil(defaults.object(forKey: key), key)
        }
    }

    /// Until a later move writes them, such a bot runs with what the preferences kept, not with an agent.json that
    /// does not have it yet, so a heartbeat turned off stays off.
    /// TODO(0.102.0, Hub 0.65.0): remove with AgentRuntimeCoordinator.moveBotSettings. Milestone: Noodle 0.101.0, Hub 0.64.0.
    func testABotWhoseSettingsCouldNotMoveRunsWithWhatThePreferencesKept() throws {
        let (_, repository, bot, defaults) = try world(allowExtended: true)
        defaults.set([bot.id.uuidString], forKey: "Noodle.access.autonomousAgents")
        defaults.set([bot.id.uuidString], forKey: "Noodle.heartbeat.disabledAgents")
        // An agent.json that can be read but not written, on every platform: saving one without a backstory is refused.
        let file = repository.storage(for: bot.id).configuration, saved = try Data(contentsOf: file)
        var unwritable = try agentJSON(repository, bot)
        unwritable["backstory"] = nil
        try JSONSerialization.data(withJSONObject: unwritable).write(to: file)
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [.codex: root.appendingPathComponent("bin/codex").path]),
                                              defaults: defaults, makeProcess: { StandInProcess($0) }, inspectHost: { _ in throw CancellationError() })

        runtime.reloadAccess(agents: [bot], repository: repository)
        XCTAssertNil(try agentJSON(repository, bot)["settings"], "Not moved")
        XCTAssertEqual(defaults.stringArray(forKey: "Noodle.heartbeat.disabledAgents"), [bot.id.uuidString])
        XCTAssertTrue(runtime.accessConfiguration.isExtended(for: bot))
        XCTAssertFalse(runtime.heartbeatConfiguration.isEnabled(for: bot.id))

        try saved.write(to: file)
        runtime.reloadAccess(agents: [bot], repository: repository)
        XCTAssertEqual(try repository.loadBotSettings(agentID: bot.id), BotSettings(heartbeat: false, extendedAccess: true))
        XCTAssertNil(defaults.object(forKey: "Noodle.heartbeat.disabledAgents"))
        XCTAssertTrue(runtime.accessConfiguration.isExtended(for: bot))
        XCTAssertFalse(runtime.heartbeatConfiguration.isEnabled(for: bot.id))

        // Once moved, the agent.json counts again.
        try repository.updateBotSettings(agentID: bot.id) { $0 = BotSettings() }
        runtime.reloadAccess(agents: [bot], repository: repository)
        XCTAssertTrue(runtime.heartbeatConfiguration.isEnabled(for: bot.id))
        XCTAssertFalse(runtime.accessConfiguration.isGranted(for: bot))
    }

    /// TODO(0.102.0, Hub 0.65.0): remove with AgentRuntimeCoordinator.moveBotSettings. Milestone: Noodle 0.101.0, Hub 0.64.0.
    func testSettingsTheMacKeptInItsPreferencesMoveIntoEachAgentJSONOnce() throws {
        let (runtime, repository, bot, defaults) = try world(allowExtended: true)
        defaults.set([bot.id.uuidString], forKey: "Noodle.access.autonomousAgents")
        defaults.set([bot.id.uuidString: ["codex"]], forKey: "Noodle.access.accountApps")
        defaults.set([bot.id.uuidString], forKey: "Noodle.heartbeat.disabledAgents")
        runtime.startAll(agents: [bot], repository: repository)

        let settings = try repository.loadBotSettings(agentID: bot.id)
        XCTAssertEqual(settings, BotSettings(heartbeat: false, extendedAccess: true, accountApps: ["codex"]))
        for key in ["Noodle.access.autonomousAgents", "Noodle.access.accountApps", "Noodle.heartbeat.disabledAgents"] {
            XCTAssertNil(defaults.object(forKey: key), key)
        }
        XCTAssertEqual(defaults.bool(forKey: AgentAccessConfiguration.unrestrictedAccessKey), true, "The host's switch stays the host's")
        XCTAssertTrue(runtime.accessConfiguration.isExtended(for: bot))
        XCTAssertFalse(runtime.heartbeatConfiguration.isEnabled(for: bot.id))
    }
}
