// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class RestrictedClaudeSandboxTests: XCTestCase {
    func testNativeClaudeToolsAndResumeInsideProductionSandbox() throws {
        let realHome = HarnessStorage.userHome
        let installed = realHome.appendingPathComponent(".local/bin/claude")
        guard FileManager.default.isExecutableFile(atPath: installed.path) else { throw XCTSkip("Claude is not installed") }
        guard let applicationPath = ProcessInfo.processInfo.environment["NOODLE_TEST_CLI_APPLICATION"] else {
            throw XCTSkip("Build Tests/build-sandbox-cli-fixture.sh and set NOODLE_TEST_CLI_APPLICATION")
        }
        let executable = try ClaudeExecutableTrust.executable(at: installed.path, home: realHome)
        let application = URL(fileURLWithPath: applicationPath)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-claude-sandbox-\(UUID())").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let messenger = application.appendingPathComponent("Contents/Helpers/messenger")
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"), launcherExecutableURL: messenger)
        let agent = try repository.createAgent(named: "Claude sandbox fixture", harnessIdentifier: "claude-code").agent
        let workspace = repository.directory(for: agent)
        // A generated tool skill, which the probe expects the harness to discover beside Messenger's.
        ToolProviderSkills.synchronize(workspace: workspace, providers: [(ToolProviderManifest(id: "applet", title: "Applet", summary: "Fixture."), [])])
        let temporary = workspace.appendingPathComponent(".noodle/tmp")
        let oauth: [String: Any] = ["accessToken": "offline-fixture", "refreshToken": "offline-refresh",
            "expiresAt": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000,
            "scopes": ["user:inference", "user:profile", "user:sessions:claude_code"],
            "subscriptionType": "max", "rateLimitTier": "default_claude_max_5x"]
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: root.appendingPathComponent("Home"),
            secret: { _, _ in try JSONSerialization.data(withJSONObject: ["claudeAiOauth": oauth]) })
        let policy = try RestrictedAgentSandbox.profile(provider: .claudeCode, workspace: workspace, repository: repository.rootURL,
            home: realHome, executable: executable, application: application, temporary: temporary)
        let policyFile = root.appendingPathComponent("cloud.sb")
        try policy.write(to: policyFile, atomically: true, encoding: .utf8)
        let outside = root.appendingPathComponent("outside-marker.txt")
        try Data("OUTSIDE_PRIVATE_MARKER".utf8).write(to: outside)
        let session = UUID()
        let metadata: [String: Any] = ["workspace": workspace.path, "home": RestrictedHarnessStorage.home(workspace: workspace).path,
            "temporary": temporary.path, "executable": executable.path, "policy": policyFile.path,
            "outside": outside.path, "configuration": repository.storage(for: agent.id).configuration.path,
            "messenger": messenger.path, "session": session.uuidString.lowercased(),
            "environment": try RestrictedAgentSandbox.environment(provider: .claudeCode, home: realHome, workspace: workspace),
            "arguments": try ClaudeLaunch.arguments(sessionID: session, resumeSession: false, model: "sonnet", effort: nil, restricted: true),
            "resumeArguments": try ClaudeLaunch.arguments(sessionID: session, resumeSession: true, model: "sonnet", effort: nil, restricted: true)]
        try JSONSerialization.data(withJSONObject: metadata).write(to: root.appendingPathComponent("fixture.json"))
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("claude-sandbox-probe.py")
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, root.path]
        process.standardOutput = output; process.standardError = output
        try process.run()
        let details = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, details)
        XCTAssertTrue(details.contains("PASS: native startup"), details)
    }

    /// Claude artifacts are off for every bot: the switch, a deny for each artifact tool and the environment variable.
    func testEveryClaudeBotRunsWithArtifactsOff() throws {
        for restricted in [false, true] {
            for apps in [false, true] {
                let arguments = try ClaudeLaunch.arguments(sessionID: UUID(), resumeSession: false, model: nil, effort: nil,
                                                           restricted: restricted, appsEnabled: apps)
                let index = try XCTUnwrap(arguments.firstIndex(of: "--settings"))
                let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
                XCTAssertEqual(settings["enableArtifact"] as? Bool, false)
                let denied = try XCTUnwrap((settings["permissions"] as? [String: Any])?["deny"] as? [String])
                for tool in ["Artifact", "ArtifactCheck", "ArtifactComments", "ArtifactData", "mcp__claude-artifacts__*"] {
                    XCTAssertTrue(denied.contains(tool), "\(tool) is denied")
                }
            }
        }
        XCTAssertEqual(ClaudeLaunch.environment["CLAUDE_CODE_DISABLE_ARTIFACT"], "1")
    }

    /// What acts on the Claude account out of Noodle's sight, or quietly stands in for Noodle's own memory and wakes,
    /// is off for every bot; Workflow, which runs only when the person asks for it, stays.
    func testEveryClaudeBotRunsWithoutAccountActionsOrItsOwnMemoryAndWakes() throws {
        for restricted in [false, true] {
            for apps in [false, true] {
                let arguments = try ClaudeLaunch.arguments(sessionID: UUID(), resumeSession: false, model: nil, effort: nil,
                                                           restricted: restricted, appsEnabled: apps)
                let index = try XCTUnwrap(arguments.firstIndex(of: "--settings"))
                let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
                XCTAssertEqual(settings["autoMemoryEnabled"] as? Bool, false)
                let denied = try XCTUnwrap((settings["permissions"] as? [String: Any])?["deny"] as? [String])
                for tool in ["RemoteTrigger", "PushNotification", "ShareOnboardingGuide", "PublishPlugin", "SavePlugin",
                             "CronCreate", "CronDelete", "CronList", "ScheduleWakeup"] {
                    XCTAssertTrue(denied.contains(tool), "\(tool) is denied")
                }
                XCTAssertFalse(denied.contains("Workflow"))
            }
        }
    }

    func testLaunchValidationAndPrivateEnvironment() throws {
        XCTAssertThrowsError(try ClaudeLaunch.arguments(sessionID: nil, resumeSession: false, model: nil, effort: nil, restricted: true))
        XCTAssertThrowsError(try ClaudeLaunch.arguments(sessionID: UUID(), resumeSession: false, model: "--settings", effort: nil, restricted: true))
        XCTAssertThrowsError(try ClaudeLaunch.arguments(sessionID: UUID(), resumeSession: false, model: nil, effort: "unknown", restricted: true))
        let id = UUID()
        let normal = try ClaudeLaunch.arguments(sessionID: id, resumeSession: false, model: nil, effort: nil, restricted: false)
        let restricted = try ClaudeLaunch.arguments(sessionID: id, resumeSession: false, model: nil, effort: nil, restricted: true)
        func settings(_ arguments: [String]) throws -> [String: Any] {
            let index = try XCTUnwrap(arguments.firstIndex(of: "--settings"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
        }
        XCTAssertEqual(try settings(normal)["disableClaudeAiConnectors"] as? Bool, true)
        XCTAssertEqual(try settings(restricted)["disableClaudeAiConnectors"] as? Bool, true)
        XCTAssertEqual(try (settings(restricted)["sandbox"] as? [String: Bool])?["enabled"], false)
        XCTAssertNil(try settings(normal)["sandbox"])
        XCTAssertEqual(ClaudeLaunch.environment, ["CLAUDE_CODE_ENTRYPOINT": "noodle", "CLAUDE_CODE_DISABLE_ARTIFACT": "1"])
        for restricted in [false, true] {
            let allowed = try ClaudeLaunch.arguments(sessionID: id, resumeSession: true, model: nil,
                effort: nil, restricted: restricted, appsEnabled: true)
            XCTAssertEqual(try settings(allowed)["disableClaudeAiConnectors"] as? Bool, false)
            XCTAssertEqual(try settings(allowed)["enableArtifact"] as? Bool, false, "Apps on claude.ai never bring artifacts back")
            XCTAssertTrue(allowed.contains("--resume"))
        }
        let workspace = URL(fileURLWithPath: "/fixture/bot/workspace"), home = URL(fileURLWithPath: "/fixture/home")
        let environment = try RestrictedAgentSandbox.environment(provider: .claudeCode, home: home, workspace: workspace)
        XCTAssertEqual(environment["HOME"], workspace.path + "/.noodle/home")
        XCTAssertEqual(environment["CLAUDE_CONFIG_DIR"], workspace.path + "/.noodle/home/.claude")
        XCTAssertEqual(environment["CLAUDE_CODE_TMPDIR"], workspace.path + "/.noodle/tmp")
        XCTAssertThrowsError(try RestrictedAgentSandbox.environment(provider: .claudeCode, home: home))
    }
}
