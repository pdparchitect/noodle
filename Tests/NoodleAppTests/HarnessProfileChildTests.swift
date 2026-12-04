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

    func testRecoveringClaudeTurnUsesTheLoginReadByTheChildAcrossRestarts() async throws {
        let f = try RuntimeCoordinatorFixture()
        defer { f.cleanUp() }
        let agent = try f.agent("Diego", harness: .claudeCode)
        let profiles = f.repository.harnessProfiles
        let original = try profiles.defaultProfile(.claudeCode)
        let first = try profiles.create(provider: .claudeCode, named: "First", now: f.clock.date)
        let second = try profiles.create(provider: .claudeCode, named: "Second", now: f.clock.date + 1)
        func login(_ token: String, for profile: HarnessProfile) throws {
            let data = try JSONSerialization.data(withJSONObject: ["claudeAiOauth": ["accessToken": token, "expiresAt": 9_000_000_000_000]])
            try data.write(to: profiles.accountHome(profile).appendingPathComponent(".credentials.json"))
        }
        try login("quota", for: original)
        try login("expired-first", for: first)
        try login("available", for: second)
        let selection = HarnessSelection(defaults: f.defaults)
        for profile in [first, second] { selection.setUsageRetries(.init(provider: .claudeCode, profile: profile.id), on: true) }
        selection.setFallbacks([.codex])
        selection.setFallback(on: true)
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
        let workspace = f.repository.directory(for: agent)
        let state = AgentStorageLayout(workspace: workspace).sessionState(provider: .claudeCode, extendedAccess: false)
        for attempt in 0..<3 {
            if attempt == 2 { try login("expired-second", for: second) }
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
            let lines = try String(contentsOf: receipts, encoding: .utf8).split(separator: "\n")
            let tokens = lines.compactMap { $0.split(separator: " ", maxSplits: 1).first.map(String.init) }
            XCTAssertEqual(tokens, ["quota", "expired-first", attempt == 2 ? "expired-second" : "available"])
            for line in lines {
                let json = try XCTUnwrap(line.split(separator: " ", maxSplits: 1).last)
                let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
                let message = try XCTUnwrap(request["message"] as? [String: Any])
                let content = try XCTUnwrap(message["content"] as? [[String: String]])
                XCTAssertTrue(content.first?["text"]?.contains(AgentWakeReason.runtimeRecovered.eventText) == true)
            }
            XCTAssertEqual(launches, attempt == 2 ? [.claudeCode, .claudeCode, .claudeCode, .codex] : [.claudeCode, .claudeCode, .claudeCode])
            XCTAssertNil(try f.repository.loadAgentHarnessProfile(agent))
        }
    }
}
