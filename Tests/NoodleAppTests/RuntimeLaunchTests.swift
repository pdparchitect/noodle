// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import NoodleCore
@testable import NoodleRuntime

@MainActor final class RuntimeLaunchTests: XCTestCase {
    func testLaunchRoutesEachHarnessAndForwardsHostDisconnectToItsSupervisor() async throws {
        let f = try HarnessRuntimeFixture()
        defer { f.cleanUp() }
        for provider in HarnessProvider.allCases {
            let wire = HarnessWire()
            wire.automaticStart = false
            let agent = AgentRecord(displayName: "Fixture", harnessIdentifier: provider.rawValue, modelIdentifier: "fixture-model")
            var failures: [ObjectIdentifier] = [], phases: [AgentRuntimePhase] = []
            let launch = AgentRuntimeLaunch(agent: agent, provider: provider, executableURL: f.root,
                workspaceURL: f.workspace, extendedAccess: false, appsEnabled: provider.supportsAccountApps,
                recoverInterruptedWork: false, onSnapshot: { snapshot in
                    XCTAssertEqual(snapshot.agentID, agent.id)
                    phases.append(snapshot.phase)
                }, onHeartbeat: {}, onUnexpectedTermination: { process, _, _ in failures.append(ObjectIdentifier(process)) })
            if provider == .muse {
                XCTAssertTrue(launch.makeProcess() is MuseAgentProcess)
                continue
            }
            let process = launch.makeProcess(connect: { wire })
            defer { process.stop { _ in } }
            process.start()
            let started = try XCTUnwrap(wire.launches.first)
            XCTAssertEqual(started.0, provider)
            XCTAssertFalse(started.1)
            XCTAssertEqual(wire.appSelections, [provider.supportsAccountApps])
            XCTAssertTrue(phases.contains(.starting))
            wire.onFailure?("Fixture disconnected")
            try await f.wait { !failures.isEmpty }
            XCTAssertEqual(failures, [ObjectIdentifier(process)])
        }
    }
}
