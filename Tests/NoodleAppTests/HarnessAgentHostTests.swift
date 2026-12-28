// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import NoodleRuntime

private final class LaunchHostFixture: AgentHostServiceFixture {
    let agent = UUID(), profile = UUID(), session = UUID()
    let path = "/fixture/claude"

    @objc func startProfileHarness(harnessIdentifier: String, agentID: String, executablePath: String, profileID: String,
                                  restricted: Bool, appsEnabled: Bool, sessionID: String?, resumeSession: Bool,
                                  modelIdentifier: String?, effortIdentifier: String?, withReply reply: @escaping (Int32, String?) -> Void) {
        XCTAssertEqual(harnessIdentifier, HarnessProvider.claudeCode.rawValue)
        XCTAssertEqual(profileID, profile.uuidString)
        checkLaunch(agentID, executablePath, sessionID, resumeSession, modelIdentifier, effortIdentifier, appsEnabled)
        reply(restricted ? 101 : 102, nil)
    }

    @objc func startRestrictedClaude(agentID: String, executablePath: String, sessionID: String?, resumeSession: Bool,
                                    modelIdentifier: String?, effortIdentifier: String?, appsEnabled: Bool,
                                    withReply reply: @escaping (Int32, String?) -> Void) {
        checkLaunch(agentID, executablePath, sessionID, resumeSession, modelIdentifier, effortIdentifier, appsEnabled)
        reply(103, nil)
    }

    @objc func start(harnessIdentifier: String, agentID: String, executablePath: String, sessionID: String?,
                    resumeSession: Bool, modelIdentifier: String?, effortIdentifier: String?, appsEnabled: Bool,
                    withReply reply: @escaping (Int32, String?) -> Void) {
        XCTAssertEqual(harnessIdentifier, HarnessProvider.claudeCode.rawValue)
        checkLaunch(agentID, executablePath, sessionID, resumeSession, modelIdentifier, effortIdentifier, appsEnabled)
        reply(104, nil)
    }

    private func checkLaunch(_ agentID: String, _ executablePath: String, _ sessionID: String?, _ resumeSession: Bool,
                             _ model: String?, _ effort: String?, _ appsEnabled: Bool) {
        XCTAssertEqual(agentID, agent.uuidString)
        XCTAssertEqual(executablePath, path)
        XCTAssertEqual(sessionID, session.uuidString)
        XCTAssertTrue(resumeSession)
        XCTAssertEqual(model, "opus")
        XCTAssertEqual(effort, "high")
        XCTAssertTrue(appsEnabled)
    }
}

@MainActor final class HarnessAgentHostTests: XCTestCase {
    func testClaudeLaunchPreservesProfileAccessAndSessionAcrossXPC() async {
        let host = LaunchHostFixture()
        for (profile, extended, expectedPID) in [(host.profile as UUID?, false, Int32(101)), (host.profile, true, 102),
                                                  (nil, false, 103), (nil, true, 104)] {
            let connection = host.connect(in: self)
            connection.profileOverride = profile
            let launched = expectation(description: "Host acknowledged Claude launch")
            connection.onFailure = { error in XCTFail(error); launched.fulfill() }
            connection.startHarness(provider: .claudeCode, agentID: host.agent, executablePath: host.path,
                extendedAccess: extended, appsEnabled: true, sessionID: host.session, resumeSession: true,
                modelIdentifier: "opus", effortIdentifier: "high") { pid, error in
                    XCTAssertNil(error)
                    XCTAssertEqual(pid, expectedPID)
                    launched.fulfill()
                }
            await fulfillment(of: [launched], timeout: 3)
            connection.invalidate()
        }
    }

    func testUnconfirmedStopKeepsTheSameXPCConnectionForRetry() async {
        final class StopHost: AgentHostServiceFixture {
            // One connection delivers its requests in order.
            private var attempts = 0
            @objc func stop(withReply reply: @escaping (Bool) -> Void) {
                attempts += 1
                reply(attempts == 2)
            }
        }
        let connection = StopHost().connect(in: self)
        for expected in [false, true] {
            let answered = expectation(description: "Host acknowledged stop")
            connection.stop { stopped in
                XCTAssertEqual(stopped, expected)
                answered.fulfill()
            }
            await fulfillment(of: [answered], timeout: 3)
        }
    }
}
