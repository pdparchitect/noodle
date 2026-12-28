// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleAgentBridge
@testable import NoodleAgentHost
import NoodleCore
import XCTest
@testable import NoodleRuntime

/// The anonymous Mac host uses only the fixture's profile store, executable and workspace.
private final class ProfileChildHost: AgentHostServiceFixture {
    let profiles: HarnessProfileStore
    let workspace: URL
    let executable: URL
    let receipts: URL

    init(profiles: HarnessProfileStore, workspace: URL, executable: URL, receipts: URL) {
        self.profiles = profiles
        self.workspace = workspace
        self.executable = executable
        self.receipts = receipts
    }

    private func prepare(profileID: UUID?, reply: (Int32, String?) -> Void) {
        do {
            let profile = try XCTUnwrap(profiles.selected(workspace: workspace, provider: .claudeCode, override: profileID))
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: profiles.loginHome(profile),
                                                 secret: { _, _ in nil })
            reply(1, nil)
        } catch { XCTFail("Preparing fixture login: \(error)"); reply(0, error.localizedDescription) }
    }

    @objc func startRestrictedClaude(agentID: String, executablePath: String, sessionID: String?, resumeSession: Bool,
                                     modelIdentifier: String?, effortIdentifier: String?, appsEnabled: Bool,
                                     withReply reply: @escaping (Int32, String?) -> Void) {
        XCTAssertEqual(executablePath, executable.path)
        prepare(profileID: nil, reply: reply)
    }

    @objc func startProfileHarness(harnessIdentifier: String, agentID: String, executablePath: String, profileID: String,
                                   restricted: Bool, appsEnabled: Bool, sessionID: String?, resumeSession: Bool,
                                   modelIdentifier: String?, effortIdentifier: String?, withReply reply: @escaping (Int32, String?) -> Void) {
        XCTAssertTrue(restricted)
        XCTAssertEqual(harnessIdentifier, HarnessProvider.claudeCode.rawValue)
        XCTAssertEqual(executablePath, executable.path)
        prepare(profileID: UUID(uuidString: profileID), reply: reply)
    }

    @objc func write(_ data: Data) {
        do {
            let child = Process(), input = Pipe(), output = Pipe()
            child.executableURL = executable
            child.arguments = [receipts.path]
            child.environment = ["HOME": RestrictedHarnessStorage.home(workspace: workspace).path]
            child.standardInput = input
            child.standardOutput = output
            try child.run()
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
            let result = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, 0)
            let client = try XCTUnwrap(NSXPCConnection.current()?.remoteObjectProxy as? AgentHostClient)
            client.receive(result, isError: false)
        } catch { XCTFail("Running fixture child: \(error)") }
    }

    @objc func stop(withReply reply: @escaping (Bool) -> Void) { reply(true) }
}

@MainActor final class HarnessProfileChildTests: XCTestCase {
    func testAgentHostChildUsesTheProfilePreparedBeforeTheSavedChoiceChanged() throws {
        let f = try RuntimeCoordinatorFixture()
        defer { f.cleanUp() }
        let agent = try f.agent(harness: .claudeCode), workspace = f.repository.directory(for: agent)
        let profiles = f.repository.harnessProfiles
        let first = try profiles.create(provider: .claudeCode, named: "First")
        let second = try profiles.create(provider: .claudeCode, named: "Second")
        let defaultProfile = try profiles.defaultProfile(.claudeCode)
        for (profile, token) in [(first, "first"), (second, "second"), (defaultProfile, "default")] {
            let data = Data(#"{"claudeAiOauth":{"accessToken":"\#(token)"}}"#.utf8)
            try data.write(to: profiles.accountHome(profile).appendingPathComponent(".credentials.json"))
        }
        func arguments(override: UUID? = nil) throws -> [String] {
            let profile = try profiles.selected(workspace: workspace, provider: .claudeCode, override: override)
            return ["agent-host"] + harnessChildArguments(provider: .claudeCode, executablePath: "/fixture/claude", agentID: agent.id.uuidString,
                sessionID: nil, resumeSession: false, model: nil, effort: nil, restricted: true, appsEnabled: false,
                profile: profile, egressPort: nil)
        }
        let fromDefault = try arguments()
        try f.repository.updateAgentHarnessProfile(agent, profile: first.id)
        let inFlight = try arguments()
        try f.repository.updateAgentHarnessProfile(agent, profile: second.id)
        func childLogin(_ argv: [String]) throws -> String? {
            let selected = try harnessChildProfile(argv[11], provider: .claudeCode, profiles: profiles)
            let profile = try XCTUnwrap(selected)
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: profiles.loginHome(profile),
                                                 profileID: profile.id, secret: { _, _ in nil })
            let file = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude").read(".credentials.json", limit: 4096)
            let json = try JSONSerialization.jsonObject(with: file) as? [String: [String: String]]
            return json?["claudeAiOauth"]?["accessToken"]
        }
        XCTAssertEqual(try childLogin(fromDefault), "default")
        XCTAssertEqual(try childLogin(inFlight), "first")
        XCTAssertEqual(try childLogin(arguments(override: first.id)), "first")
        XCTAssertEqual(try childLogin(arguments()), "second")
        try profiles.delete(first)
        XCTAssertThrowsError(try childLogin(inFlight))
        XCTAssertThrowsError(try harnessChildProfile("", provider: .claudeCode, profiles: profiles))
        XCTAssertThrowsError(try harnessChildProfile("invalid", provider: .claudeCode, profiles: profiles))
        XCTAssertThrowsError(try harnessChildProfile(second.id.uuidString, provider: .codex, profiles: profiles))
        XCTAssertNil(try harnessChildProfile("", provider: .apple, profiles: profiles))
    }

    private func login(_ token: String, for profile: HarnessProfile, in profiles: HarnessProfileStore) throws {
        let data = try JSONSerialization.data(withJSONObject: ["claudeAiOauth": ["accessToken": token, "expiresAt": 9_000_000_000_000]])
        try data.write(to: profiles.accountHome(profile).appendingPathComponent(".credentials.json"))
    }

    private func claudeExecutable(_ f: RuntimeCoordinatorFixture) throws -> URL {
        let executable = f.root.appendingPathComponent("bin/claude")
        try Data("""
        #!/bin/sh
        set -eu
        token=$(/usr/bin/plutil -extract claudeAiOauth.accessToken raw -o - "$HOME/.claude/.credentials.json")
        printf '%s ' "$token" >> "$1"
        /bin/cat >> "$1"
        case "$token" in
          quota) echo '{"type":"result","is_error":true,"result":"Claude AI usage limit reached"}' ;;
          expired-second) echo '{"type":"result","is_error":true,"result":"Failed to authenticate. API Error: 401 OAuth access token has expired. Re-authenticate to continue."}' ;;
          expired-first) echo '{"type":"result","is_error":true,"result":"API Error: 401 OAuth access token has expired. Re-authenticate to continue."}' ;;
          available) echo '{"type":"result","is_error":false,"result":"done"}' ;;
          *) exit 1 ;;
        esac
        """.utf8).write(to: executable)
        return executable
    }

    private func requests(at receipts: URL) throws -> [(token: String, text: String)] {
        try String(contentsOf: receipts, encoding: .utf8).split(separator: "\n").map { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            let json = try XCTUnwrap(parts.last)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let message = try XCTUnwrap(request["message"] as? [String: Any])
            let content = try XCTUnwrap(message["content"] as? [[String: String]])
            return (String(try XCTUnwrap(parts.first)), try XCTUnwrap(content.first?["text"]))
        }
    }

    func testRelaunchDuringCodexFallbackRecoversOnceOnRenewedClaudeProfile() async throws {
        try await relaunchAfterCodexFallback(completed: false)
    }

    func testRelaunchAfterCodexCompletesDoesNotReplayTheTurnOnClaude() async throws {
        try await relaunchAfterCodexFallback(completed: true)
    }

    private func relaunchAfterCodexFallback(completed: Bool) async throws {
        let f = try RuntimeCoordinatorFixture()
        defer { f.cleanUp() }
        let agent = try f.agent("Diego", harness: .claudeCode)
        let profiles = f.repository.harnessProfiles
        let backup = try profiles.create(provider: .claudeCode, named: "Backup")
        try login("expired-first", for: profiles.defaultProfile(.claudeCode), in: profiles)
        try login("expired-second", for: backup, in: profiles)
        let selection = HarnessSelection(defaults: f.defaults)
        selection.setUsageRetries(.init(provider: .claudeCode, profile: backup.id), on: true)
        selection.setFallbacks([.codex])
        selection.setFallback(on: true)

        let executable = try claudeExecutable(f), receipts = f.root.appendingPathComponent("turns")
        let layout = f.repository.storage(for: agent.id)
        let claude = AgentTurnRecovery(sessionStateURL: layout.sessionState(provider: .claudeCode, extendedAccess: false))
        let codex = AgentTurnRecovery(sessionStateURL: layout.sessionState(provider: .codex, extendedAccess: false))
        func reopen(_ wire: HarnessWire) throws -> AgentRuntimeCoordinator {
            let repository = WorkspaceRepository(rootURL: f.repository.rootURL)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: f.suite))
            let runtime = AgentRuntimeCoordinator(discovery: f.discovery, defaults: defaults,
                harnesses: HarnessSelection(defaults: defaults), makeProcess: { launch in
                    if launch.provider == .codex { return launch.makeProcess(connect: { wire }) }
                    let host = ProfileChildHost(profiles: repository.harnessProfiles, workspace: launch.workspaceURL,
                                                executable: executable, receipts: receipts)
                    return launch.makeProcess(connect: { try launch.hostConnection { host.connect(in: self) } })
                }, inspectHost: { _ in throw CancellationError() }, sleep: { try await f.clock.sleep($0) }, now: { f.clock.date })
            runtime.startAll(agents: try repository.loadAgents(), repository: repository)
            return runtime
        }

        do {
            let wire = HarnessWire(), runtime = try reopen(wire)
            defer { runtime.stopAll() }
            try await f.clock.waitUntil { runtime.snapshot(for: agent.id).phase == .ready }
            runtime.notify([agent], repository: f.repository)
            try await f.clock.waitUntil(timeout: .seconds(15)) { wire.count("initialize") == 1 }
            XCTAssertEqual(runtime.runningHarness(for: agent.id), .codex)
            XCTAssertEqual(try requests(at: receipts).map(\.token), ["expired-first", "expired-second"])
            try wire.reply("initialize")
            try await f.clock.waitUntil { wire.count("thread/start") == 1 }
            try wire.reply("thread/start", result: ["thread": ["id": "fallback-thread"]])
            try await f.clock.waitUntil { wire.count("thread/name/set") == 1 }
            try wire.reply("thread/name/set")
            try await f.clock.waitUntil { wire.count("turn/start") == 1 }
            let params = try XCTUnwrap(wire.last("turn/start")["params"] as? [String: Any])
            let input = try XCTUnwrap(params["input"] as? [[String: Any]])
            XCTAssertTrue((input.first?["text"] as? String)?.contains(AgentWakeReason.runtimeRecovered.eventText) == true)
            XCTAssertTrue(codex.hasUnfinishedTurn)
            try wire.reply("turn/start", result: ["turn": ["id": "fallback-turn"]])
            if completed {
                wire.emit(["method": "turn/completed", "params": ["threadId": "fallback-thread",
                    "turn": ["id": "fallback-turn", "status": "completed"]]])
                try await f.clock.waitUntil { runtime.snapshot(for: agent.id).phase == .ready && !codex.hasUnfinishedTurn }
            }
        }
        XCTAssertEqual(codex.hasUnfinishedTurn, !completed)
        XCTAssertFalse(claude.hasUnfinishedTurn)
        try login("available", for: backup, in: profiles)
        if !completed {
            let wire = HarnessWire(), runtime = try reopen(wire)
            defer { runtime.stopAll() }
            XCTAssertTrue(claude.hasUnfinishedTurn, "Startup must carry the unfinished Codex turn back to Claude")
            try await f.clock.waitUntil(timeout: .seconds(15)) {
                wire.count("initialize") > 0 || (runtime.runningProfile(for: agent, repository: f.repository) == backup.id
                    && runtime.snapshot(for: agent.id).phase == .ready && !claude.hasUnfinishedTurn)
            }
            XCTAssertEqual(wire.launches.count, 0)
            XCTAssertEqual(runtime.runningProfile(for: agent, repository: f.repository), backup.id)
            let accepted = try requests(at: receipts).filter { $0.token == "available" }
            XCTAssertEqual(accepted.count, 1)
            XCTAssertTrue(try XCTUnwrap(accepted.first).text.contains(AgentWakeReason.runtimeRecovered.eventText))
            XCTAssertFalse(codex.hasUnfinishedTurn)
            XCTAssertFalse(claude.hasUnfinishedTurn)
        }
        let beforeIdleLaunch = try Data(contentsOf: receipts)
        let wire = HarnessWire(), idle = try reopen(wire)
        defer { idle.stopAll() }
        try await f.clock.waitUntil { idle.snapshot(for: agent.id).phase == .ready || !wire.launches.isEmpty }
        XCTAssertTrue(wire.launches.isEmpty)
        XCTAssertEqual(try Data(contentsOf: receipts), beforeIdleLaunch, "The next launch must not replay completed work")
        XCTAssertFalse(claude.hasUnfinishedTurn)
        XCTAssertFalse(codex.hasUnfinishedTurn)
    }

    func testRecoveringClaudeTurnUsesTheLoginReadByTheChildAcrossRestarts() async throws {
        let f = try RuntimeCoordinatorFixture()
        defer { f.cleanUp() }
        let agent = try f.agent("Diego", harness: .claudeCode)
        let profiles = f.repository.harnessProfiles
        let original = try profiles.defaultProfile(.claudeCode)
        let first = try profiles.create(provider: .claudeCode, named: "First", now: f.clock.date)
        let second = try profiles.create(provider: .claudeCode, named: "Second", now: f.clock.date + 1)
        try login("quota", for: original, in: profiles)
        try login("expired-first", for: first, in: profiles)
        try login("available", for: second, in: profiles)
        let selection = HarnessSelection(defaults: f.defaults)
        for profile in [first, second] { selection.setUsageRetries(.init(provider: .claudeCode, profile: profile.id), on: true) }
        selection.setFallbacks([.codex])
        selection.setFallback(on: true)
        let executable = try claudeExecutable(f)
        let workspace = f.repository.directory(for: agent)
        let state = AgentStorageLayout(workspace: workspace).sessionState(provider: .claudeCode, extendedAccess: false)
        for attempt in 0..<3 {
            if attempt == 2 { try login("expired-second", for: second, in: profiles) }
            var recovery = AgentTurnRecovery(sessionStateURL: state)
            try recovery.begin()
            let receipts = f.root.appendingPathComponent("requests-\(attempt)")
            var launches: [HarnessProvider] = []
            let runtime = AgentRuntimeCoordinator(discovery: f.discovery, defaults: f.defaults,
                harnesses: HarnessSelection(defaults: f.defaults), makeProcess: { launch in
                    launches.append(launch.provider)
                    if launch.provider != .claudeCode { return f.factory.make(launch) }
                    let host = ProfileChildHost(profiles: profiles, workspace: workspace, executable: executable, receipts: receipts)
                    return launch.makeProcess(connect: { try launch.hostConnection { host.connect(in: self) } })
                }, inspectHost: { _ in throw CancellationError() }, sleep: { try await f.clock.sleep($0) }, now: { f.clock.date })
            defer { runtime.stopAll() }
            runtime.start(agent: agent, repository: f.repository)
            // Either outcome ends the retry chain, including an unexpected switch to Codex.
            try await f.clock.waitUntil(timeout: .seconds(15)) { launches.contains(.codex) || !recovery.hasUnfinishedTurn }
            let turns = try requests(at: receipts)
            // A restart remembers that the own login is used up and which one worked, and starts there; once that
            // one needs signing in, the bot goes on to Codex, since the first spare still needs it too.
            let expected: [String] = switch attempt {
            case 0: ["quota", "expired-first", "available"]
            case 1: ["available"]
            default: ["expired-second"]
            }
            XCTAssertEqual(turns.map(\.token), expected)
            for turn in turns { XCTAssertTrue(turn.text.contains(AgentWakeReason.runtimeRecovered.eventText)) }
            let started: [HarnessProvider] = switch attempt {
            case 0: [.claudeCode, .claudeCode, .claudeCode]
            case 1: [.claudeCode]
            default: [.claudeCode, .codex]
            }
            XCTAssertEqual(launches, started)
            XCTAssertNil(try f.repository.loadAgentHarnessProfile(agent))
        }
    }
}
