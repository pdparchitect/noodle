// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleRuntime

@MainActor final class RuntimeCoordinatorAccessTests: XCTestCase {
    private func fixture() throws -> RuntimeCoordinatorFixture {
        let f = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        return f
    }

    /// What the bot's agent.json grants, as the bot would run with it on this host.
    private func saved(_ f: RuntimeCoordinatorFixture, _ agent: AgentRecord) throws -> AgentAccessConfiguration {
        var access = AgentAccessConfiguration(unrestrictedAccessTurnedOn: f.defaults.bool(forKey: AgentAccessConfiguration.unrestrictedAccessKey))
        access.apply(try f.repository.loadBotSettings(agentID: agent.id), for: agent.id)
        return access
    }

    func testAppsGrantWaitsForStopAndDoesNotGrantSystemAccess() throws {
        for provider: HarnessProvider in [.codex, .claudeCode] {
            let f = try fixture(), agent = try f.agent(harness: provider), process = try f.start(agent)
            XCTAssertFalse(process.launch.appsEnabled)
            process.automaticallyStops = false
            f.runtime.setAppsEnabled(true, agent: agent, repository: f.repository)
            XCTAssertFalse(try saved(f, agent).appsEnabled(for: agent))
            f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
            XCTAssertEqual(process.stops, 1)
            process.finishStop(true)
            XCTAssertTrue(try saved(f, agent).appsEnabled(for: agent))
            XCTAssertTrue(try XCTUnwrap(f.factory.processes.last).launch.appsEnabled)
            XCTAssertFalse(try XCTUnwrap(f.factory.processes.last).launch.extendedAccess)
        }
    }

    func testAppsRevocationPersistsBeforeFailedStopAndKickKeepsItRevoked() throws {
        let f = try fixture(), agent = try f.agent()
        f.runtime.setAppsEnabled(true, agent: agent, repository: f.repository)
        let process = try XCTUnwrap(f.factory.processes.last)
        process.automaticallyStops = false
        f.runtime.setAppsEnabled(false, agent: agent, repository: f.repository)
        XCTAssertFalse(try saved(f, agent).appsEnabled(for: agent))
        process.finishStop(false)
        f.runtime.start(agent: agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertNil(f.runtime.kick(agent: agent, repository: f.repository))
        process.finishStop(true)
        XCTAssertFalse(try XCTUnwrap(f.factory.processes.last).launch.appsEnabled)
        XCTAssertEqual(f.factory.processes.count, 2)
    }

    func testFailedOrCancelledAppsGrantNeverPersists() throws {
        for shutdown in [false, true] {
            let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
            process.automaticallyStops = false
            f.runtime.setAppsEnabled(true, agent: agent, repository: f.repository)
            if shutdown { f.runtime.stopAll() }
            process.finishStop(shutdown)
            XCTAssertFalse(try saved(f, agent).appsEnabled(for: agent))
            XCTAssertEqual(f.factory.processes.count, 1)
        }
    }

    func testAppsCannotBeEnabledForUnsupportedHarnessAndDeletionRevokesGrant() throws {
        let f = try fixture(), agent = try f.agent(), unsupported = try f.agent(harness: .grokBuild)
        f.runtime.setAppsEnabled(true, agent: unsupported, repository: f.repository)
        XCTAssertFalse(f.runtime.accessConfiguration.appsEnabled(for: unsupported))
        XCTAssertTrue(f.factory.processes.isEmpty)
        f.runtime.setAppsEnabled(true, agent: agent, repository: f.repository)
        XCTAssertTrue(try saved(f, agent).appsEnabled(for: agent))
        try f.runtime.deleteAgent(agent, repository: f.repository)
        XCTAssertFalse(f.runtime.accessConfiguration.appsEnabled(for: agent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.repository.storage(for: agent.id).configuration.path),
                       "Its agent.json, with the grant, goes with it")
    }

    /// File › Export and Import in Noodle, Pion and Rook: a bot moving out, chosen or in a group chosen, stops and is
    /// archived here, marked as moved, so it never runs in two places; the export brings it back under its own ID,
    /// running again where it lands.
    func testMovingABotOutStopsAndArchivesItAndItsExportImportsUnderItsOwnID() throws {
        let f = try fixture(), agent = try f.agent("Diego"), process = try f.start(agent)
        let group = try f.repository.createGroup(named: "CBK Dev", participantIDs: [agent.id], existingAgents: f.repository.loadAgents())
        let folder = f.root.appendingPathComponent("Bundles")

        let bundle = try f.runtime.moveOut(bots: [], groups: [group.id], into: folder, repository: f.repository)

        XCTAssertEqual(bundle.lastPathComponent, "CBK Dev.\(NoodleExport.fileExtension)")
        XCTAssertEqual(process.stops, 1)
        XCTAssertTrue(f.repository.isMovedOut(agent.id))
        XCTAssertThrowsError(try f.runtime.importExport(from: bundle, repository: f.repository), "It is here already")

        try f.repository.deleteAgent(agent)
        try f.repository.deleteConversation(id: group.id)
        let imported = try XCTUnwrap(f.runtime.importExport(from: bundle, repository: f.repository).bots.first)
        XCTAssertEqual(imported.id, agent.id)
        XCTAssertNil(imported.archivedAt)
    }

    func testUnrestrictedAccessStaysOffUntilTurnedOnOutsideTheApp() throws {
        let f = try fixture(), agent = try f.agent()
        f.defaults.removeObject(forKey: "AllowUnrestrictedAccess")
        f.runtime.reconcile(agents: [], repository: f.repository, immediately: true)
        _ = try f.start(agent)
        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1, "Nothing restarts")
        XCTAssertFalse(f.runtime.accessConfiguration.isGranted(for: agent), "The grant is refused, not kept for later")

        // As a bot folder copied in with its grant brings it.
        try f.repository.updateBotSettings(agentID: agent.id) { $0.extendedAccess = true }
        f.runtime.reloadAccess(agents: [agent], repository: f.repository)
        f.runtime.reconcile(agents: [agent], repository: f.repository, immediately: true)
        XCTAssertFalse(f.runtime.accessConfiguration.isExtended(for: agent), "An earlier grant waits")
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertFalse(try XCTUnwrap(f.factory.processes.last).launch.extendedAccess)

        f.defaults.set(true, forKey: "AllowUnrestrictedAccess")
        f.runtime.reconcile(agents: [agent], repository: f.repository, immediately: true)
        XCTAssertTrue(f.runtime.accessConfiguration.isExtended(for: agent))
        XCTAssertEqual(f.factory.processes.count, 2, "Turning it on restarts the bot unrestricted")
        XCTAssertTrue(try XCTUnwrap(f.factory.processes.last).launch.extendedAccess)
    }

    func testGrantIsPersistedOnlyAfterTheRestrictedProcessStops() throws {
        let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
        process.automaticallyStops = false
        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        XCTAssertFalse(try saved(f, agent).isExtended(for: agent))
        XCTAssertEqual(f.factory.processes.count, 1)
        f.runtime.setExtendedAccess(false, agent: agent, repository: f.repository)
        XCTAssertEqual(process.stops, 1)
        process.finishStop(true)
        XCTAssertTrue(try saved(f, agent).isExtended(for: agent))
        XCTAssertTrue(f.factory.processes.last!.launch.extendedAccess)
        XCTAssertEqual(f.factory.processes.count, 2)
    }

    func testRevocationPersistsBeforeStopAndFailedStopCannotRestart() throws {
        let f = try fixture(), agent = try f.agent()
        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        let process = try XCTUnwrap(f.factory.processes.last)
        process.automaticallyStops = false
        f.runtime.setExtendedAccess(false, agent: agent, repository: f.repository)
        XCTAssertFalse(try saved(f, agent).isExtended(for: agent))
        process.finishStop(false)
        f.runtime.start(agent: agent, repository: f.repository)
        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertFalse(f.runtime.accessConfiguration.isExtended(for: agent))
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).phase, .failed)
        XCTAssertTrue(f.runtime.snapshot(for: agent.id).detail.contains("Could not confirm"))
    }

    func testFailedGrantAndShutdownNeverPersistBroaderAccess() throws {
        for shutdown in [false, true] {
            let f = try fixture(), agent = try f.agent(), process = try f.start(agent)
            process.automaticallyStops = false
            f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
            if shutdown { f.runtime.stopAll() }
            process.finishStop(shutdown)
            XCTAssertFalse(try saved(f, agent).isExtended(for: agent))
            XCTAssertEqual(f.factory.processes.count, 1)
        }
    }

    func testClaudeCanSwitchFromRestrictedToAutonomousAndBack() throws {
        let f = try fixture(), agent = try f.agent(harness: .claudeCode)
        let restricted = try f.start(agent)
        XCTAssertFalse(restricted.launch.extendedAccess)
        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        XCTAssertEqual(restricted.stops, 1)
        let autonomous = try XCTUnwrap(f.factory.processes.last)
        XCTAssertTrue(autonomous.launch.extendedAccess)
        f.runtime.setExtendedAccess(false, agent: agent, repository: f.repository)
        XCTAssertEqual(autonomous.stops, 1)
        XCTAssertFalse(try XCTUnwrap(f.factory.processes.last).launch.extendedAccess)
        XCTAssertFalse(try saved(f, agent).isExtended(for: agent))
        XCTAssertEqual(f.factory.processes.count, 3)
    }

    func testDeletingOneBotRevokesOnlyItsAccess() throws {
        let f = try fixture(), a = try f.agent("A"), b = try f.agent("B")
        f.runtime.setExtendedAccess(true, agent: a, repository: f.repository)
        f.runtime.setExtendedAccess(true, agent: b, repository: f.repository)
        f.runtime.stop(agentID: a.id)
        XCTAssertFalse(f.runtime.accessConfiguration.isExtended(for: a))
        XCTAssertTrue(f.runtime.accessConfiguration.isExtended(for: b))
        XCTAssertTrue(try saved(f, b).isExtended(for: b))
        XCTAssertEqual(f.runtime.snapshot(for: b.id).phase, .ready)
    }

    func testOldStopCompletionCannotFinishANewerAccessChange() throws {
        let f = try fixture(), agent = try f.agent(), old = try f.start(agent)
        old.automaticallyStops = false
        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        let staleReply = try XCTUnwrap(old.stopCompletions.first)
        f.runtime.stop(agentID: agent.id)
        old.finishStop(true)
        let current = try f.start(agent)
        current.automaticallyStops = false
        f.runtime.setExtendedAccess(true, agent: agent, repository: f.repository)
        staleReply(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertFalse(f.runtime.accessConfiguration.isExtended(for: agent))
        XCTAssertTrue(f.runtime.changingAccess.contains(agent.id))
        current.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertTrue(f.runtime.accessConfiguration.isExtended(for: agent))
    }

    func testOldRestartCompletionCannotFinishANewerRestart() throws {
        let f = try fixture(), agent = try f.agent(), old = try f.start(agent)
        old.automaticallyStops = false
        f.runtime.restart(agent: agent, repository: f.repository)
        let staleReply = try XCTUnwrap(old.stopCompletions.first)
        f.runtime.stop(agentID: agent.id)
        old.finishStop(true)
        let current = try f.start(agent)
        current.automaticallyStops = false
        var updated = agent
        updated.modelIdentifier = "replacement-model"
        f.runtime.restart(agent: updated, repository: f.repository)
        staleReply(true)
        XCTAssertEqual(f.factory.processes.count, 2)
        XCTAssertTrue(f.runtime.changingAccess.contains(agent.id))
        current.finishStop(true)
        XCTAssertEqual(f.factory.processes.count, 3)
        XCTAssertEqual(f.factory.processes.last?.configuration.modelIdentifier, "replacement-model")
    }
}

@MainActor final class ExportRequestTests: XCTestCase {
    /// The export link opens the window once: a main window opened later, after the window was closed, finds
    /// nothing left to open.
    func testTheExportLinkOpensTheWindowOnce() throws {
        let fixture = try StoreFixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        XCTAssertFalse(store.takeExportRequest(), "Nothing asked for yet")
        XCTAssertTrue(store.openExportLink(URL(string: "noodle://\(NoodleStore.exportHost)")!))
        XCTAssertTrue(store.takeExportRequest(), "The first main window opens it")
        XCTAssertFalse(store.takeExportRequest(), "A main window opened later does not open it again")
    }
}
