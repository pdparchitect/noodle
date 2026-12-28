// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
#if canImport(Glibc)
import Glibc
#endif
import Foundation
import HubLink
import NoodleCore
import NoodleRuntime
@testable import NoodleHarnessExecution
@testable import ServerCore
import XCTest

/// A bot's harness run for real in this machine's isolation, bubblewrap on Linux and Seatbelt on a Mac: it
/// talks over its pipes, works on its own copy of its login, sees only its own bot, and everything it started
/// ends when it is stopped or exits. Skipped where the isolation cannot be made.
@MainActor final class SandboxedHarnessTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!
    private var bot: AgentRecord!
    private var workspace: URL!
    private var logins: ServerLogins!
    private var output = Data()
    private var errors = Data()
    private var exited: Int32?
    /// The harness's process, to say what became of it when it does not seem to exit.
    private var started: Int32 = 0
    /// What had arrived when the harness was reported gone.
    private var outputAtExit = Data()

    override func setUp() async throws {
        if let problem = PlatformHarnessIsolation().problem() { throw XCTSkip(problem) }

        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())").resolvingSymlinksInPath()
        repository = WorkspaceRepository(rootURL: root)
        bot = try repository.createAgent(named: "Alfred", harnessIdentifier: "claude-code").agent
        workspace = repository.directory(for: bot)
        logins = ServerLogins(configuration: try ServerConfiguration(yaml: "harnesses:\n  claude-code: /bin/sh\n"),
                              profiles: repository.harnessProfiles)
        // The server's Claude Code login, as `noodlectl harness login claude-code` leaves it.
        let account = logins.profiles.accountHome(try logins.login(.claudeCode, profile: nil))
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{"accessToken":"the-login","refreshToken":"r","expiresAt":4102444800000}}"#.utf8)
            .write(to: account.appendingPathComponent(".credentials.json"))
        try Data("the server's secret".utf8).write(to: root.appendingPathComponent("access.json"))
        let other = root.appendingPathComponent("Agents/other/workspace")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("another bot's secret".utf8).write(to: other.appendingPathComponent("memory.md"))
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// A stand-in for Claude Code, installed in its own folder like the admin's.
    private func harness(_ script: String) throws -> URL {
        let folder = root.appendingPathComponent("Install/claude", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let program = folder.appendingPathComponent("claude")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return program
    }

    private func start(_ program: URL, provider: HarnessProvider = .claudeCode,
                       isolation: any HarnessIsolation = PlatformHarnessIsolation()) async throws -> SandboxedHarnessConnection {
        let connection = SandboxedHarnessConnection(workspace: workspace, logins: logins, profileOverride: nil, isolation: isolation)
        connection.onData = { [unowned self] data, isError in isError ? errors.append(data) : output.append(data) }
        connection.onExit = { [unowned self] in
            exited = $0
            outputAtExit = output
        }
        addTeardownBlock { @MainActor in connection.invalidate() }
        let failure: String? = await withCheckedContinuation { continuation in
            connection.startHarness(provider: provider, agentID: UUID(), executablePath: program.path, extendedAccess: false,
                                    appsEnabled: false, sessionID: UUID(), resumeSession: false, modelIdentifier: nil,
                                    effortIdentifier: nil) { [unowned self] process, error in
                started = process
                continuation.resume(returning: error)
            }
        }
        if let failure { throw HarnessSetupError(failure) }
        return connection
    }

    private func waitForExit(within seconds: Double = 10) async throws -> Int32 {
        let deadline = Date().addingTimeInterval(seconds)
        while exited == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        // Running means it never ended; a zombie, that its end was never collected; gone, that its output never closed.
        let state = (try? String(contentsOfFile: "/proc/\(started)/stat", encoding: .utf8))
            .flatMap { $0.split(separator: ")").last?.split(separator: " ").first.map(String.init) }
            ?? (FileManager.default.fileExists(atPath: "/proc/self/stat") ? "gone" : "unknown")
        return try XCTUnwrap(exited, "the harness did not exit (process \(started): \(state)); output: \(String(decoding: output, as: UTF8.self)) errors: \(String(decoding: errors, as: UTF8.self))")
    }

    private var text: String { String(decoding: output, as: UTF8.self) }

    /// The workspace as the kernel spells it, which a Mac's /var differs from.
    private var workspacePath: String {
        guard let resolved = realpath(workspace.path, nil) else { return workspace.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A background tool that writes a growing count into `beat` in the workspace, for as long as it runs.
    private let beating = "(i=0; while true; do i=$((i+1)); echo $i > beat; sleep 0.05; done) &"

    /// Whether the count in `beat` stays where it is: whatever wrote it has ended.
    private func beatStopped() async throws -> Bool {
        let beat = workspace.appendingPathComponent("beat")
        let last = try Data(contentsOf: beat)
        try await Task.sleep(for: .milliseconds(500))
        return try Data(contentsOf: beat) == last
    }

    private func waitForBeat() async throws {
        let beat = workspace.appendingPathComponent("beat")
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: beat.path), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testTheHarnessTalksOverItsPipesFromItsWorkspace() async throws {
        let connection = try await start(try harness("""
        echo "cwd=$(pwd -P)"
        echo "home=$HOME"
        echo "login=$(cat "$CLAUDE_CONFIG_DIR/.credentials.json")"
        echo "args=$*"
        read line
        echo "got=$line"
        echo oops >&2
        exit 3
        """))
        connection.write(Data("hello\n".utf8))
        let status = try await waitForExit()
        XCTAssertEqual(status, 3)
        XCTAssertTrue(text.contains("cwd=\(workspacePath)\n"), text)
        XCTAssertTrue(text.contains("home=\(workspace.path)/.noodle/home\n"), text)
        XCTAssertTrue(text.contains("the-login"), text)
        XCTAssertTrue(text.contains("--input-format stream-json"), text)
        XCTAssertTrue(text.contains("got=hello\n"), text)
        XCTAssertEqual(String(decoding: errors, as: UTF8.self), "oops\n")
    }

    /// Everything a harness wrote has arrived, in order, by the time it is reported gone.
    func testTheHarnessIsReportedGoneOnlyAfterAllItsOutput() async throws {
        _ = try await start(try harness("""
        i=0
        while [ $i -lt 2000 ]; do echo "line $i"; i=$((i+1)); done
        """))
        let status = try await waitForExit()
        XCTAssertEqual(status, 0)
        let expected = (0..<2000).map { "line \($0)\n" }.joined()
        XCTAssertEqual(String(decoding: outputAtExit, as: UTF8.self), expected)
    }

    func testTheHarnessSeesOnlyItsOwnBot() async throws {
        _ = try await start(try harness("""
        cat \(root.path)/access.json 2>/dev/null || echo "no access"
        cat \(root.path)/Agents/other/workspace/memory.md 2>/dev/null || echo "no other bot"
        touch ../agent.json 2>/dev/null || echo "package read-only"
        echo kept > notes.md && echo "workspace writable"
        { ls /home; ls /Users; } 2>/dev/null | grep -q . && echo "home visible" || echo "no home"
        """))
        let status = try await waitForExit()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(text, "no access\nno other bot\npackage read-only\nworkspace writable\nno home\n")
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("notes.md"), encoding: .utf8), "kept\n")
    }

    /// Tools a harness leaves running in the background end with it.
    func testStoppingEndsEverythingTheHarnessStarted() async throws {
        let connection = try await start(try harness("""
        \(beating)
        echo started
        exec cat
        """))
        try await waitForBeat()
        let stopped = await withCheckedContinuation { continuation in connection.stop { continuation.resume(returning: $0) } }
        XCTAssertTrue(stopped)
        let ended = try await beatStopped()
        XCTAssertTrue(ended, "a background tool kept running")
    }

    /// A harness that exits by itself takes its tools with it, so they cannot keep it from being reported gone.
    func testToolsEndWhenTheHarnessExits() async throws {
        _ = try await start(try harness("""
        \(beating)
        while [ ! -f beat ]; do sleep 0.05; done
        echo started
        exit 4
        """))
        let status = try await waitForExit()
        XCTAssertEqual(status, 4)
        let ended = try await beatStopped()
        XCTAssertTrue(ended, "a background tool kept running")
    }

    #if os(Linux)
    /// A harness cannot reach the parts of the kernel most escapes go through: it makes no namespaces of its own,
    /// where it would be root, and every system call it makes passes noodled's filter.
    func testTheHarnessMakesNoNamespacesAndRunsUnderTheFilter() async throws {
        _ = try await start(try harness("""
        grep '^Seccomp:' /proc/self/status
        unshare -U true 2>/dev/null && echo "namespace made" || echo "namespace refused"
        """))
        let status = try await waitForExit()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(text, "Seccomp:\t2\nnamespace refused\n")
    }

    /// A bot joins its person's control group before anything of it runs, so it is never outside their limits.
    func testTheHarnessJoinsItsPersonsGroupBeforeItRuns() async throws {
        let group = root.appendingPathComponent("group", isDirectory: true)
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        try Data().write(to: group.appendingPathComponent("cgroup.procs"))
        _ = try await start(try harness("echo ran"), isolation: HarnessSandbox(group: group))
        let status = try await waitForExit()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(text, "ran\n")
        let joined = try String(contentsOf: group.appendingPathComponent("cgroup.procs"), encoding: .utf8)
        XCTAssertNotNil(Int32(joined.trimmingCharacters(in: .whitespacesAndNewlines)), joined)
    }

    /// Rather than running without the limits it should have.
    func testABotThatCannotJoinItsGroupDoesNotRun() async throws {
        _ = try await start(try harness("echo ran"), isolation: HarnessSandbox(group: root.appendingPathComponent("gone")))
        let status = try await waitForExit()
        XCTAssertNotEqual(status, 0)
        XCTAssertFalse(text.contains("ran"), text)
    }
    #endif

    /// The bot's messenger, run from inside its sandbox as a harness runs it, reaches the server's broker. On Linux
    /// the sandbox has process IDs of its own, where the server's is not there to see.
    func testTheMessengerReachesTheServerFromInsideTheSandbox() async throws {
        let noodled = try Self.builtNoodled()
        HarnessSandbox.messengerForTests = noodled
        defer { HarnessSandbox.messengerForTests = nil }
        let skill = workspace.appendingPathComponent(".agents/skills/messenger", isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: skill.appendingPathComponent("messenger"), withDestinationURL: noodled)
        let broker = MessengerBroker(repository: repository)
        try broker.start(agents: [bot])
        defer { broker.stop() }

        _ = try await start(try harness("""
        ./.agents/skills/messenger/messenger --list-conversations 2>&1
        echo "exit=$?"
        """))
        let status = try await waitForExit(within: 30)
        XCTAssertEqual(status, 0)
        XCTAssertTrue(text.contains("exit=0\n"), text)
        XCTAssertTrue(text.contains(bot.id.uuidString), text)
    }

    /// noodled as `swift test` built it beside these tests, which the sandbox runs as the bot's messenger.
    private static func builtNoodled() throws -> URL {
        let bundle = Bundle(for: SandboxedHarnessTests.self).bundleURL
        let candidates = [bundle, bundle.deletingLastPathComponent()].map { $0.appendingPathComponent("noodled") }
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) { return found }
        let reason = "noodled is not built beside the tests, in \(bundle.deletingLastPathComponent().path)."
        if ProcessInfo.processInfo.environment["CI"] == "true" { throw HarnessSetupError(reason) }
        throw XCTSkip(reason)
    }

    func testOnlyClaudeCodeAndCodexRun() async throws {
        do {
            _ = try await start(try harness("exit 0"), provider: .grokBuild)
            XCTFail("Grok Build started")
        } catch {
            XCTAssertEqual(error.localizedDescription, "noodled runs only Codex and Claude Code.")
        }
    }

    /// The bot's copy of its login holds no refresh token, so Claude Code in the bot cannot renew it. The server
    /// renews a login about to expire before the bot starts on it, outside the sandbox, and the bot starts on the
    /// new access token.
    func testABotStartsOnARenewalOfALoginAboutToExpireWithoutItsRefreshToken() async throws {
        let account = logins.profiles.accountHome(try logins.login(.claudeCode, profile: nil))
        let soon = Int((Date().timeIntervalSince1970 + 10 * 60) * 1000)
        try Data(#"{"claudeAiOauth":{"accessToken":"the-login","refreshToken":"r","expiresAt":\#(soon)}}"#.utf8)
            .write(to: account.appendingPathComponent(".credentials.json"))
        // As Claude Code renews a login about to expire when it starts, which the server has it do on its own copy.
        // Only that copy holds the refresh token; a bot given it would wait here and never exit.
        _ = try await start(try harness("""
        if /usr/bin/grep -q '"refreshToken":"r"' "$CLAUDE_CONFIG_DIR/.credentials.json"; then
          printf '%s' '{"claudeAiOauth":{"accessToken":"renewed","refreshToken":"r2","expiresAt":4102444800000}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
          exec /bin/sleep 30
        fi
        echo "login=$(cat "$CLAUDE_CONFIG_DIR/.credentials.json")"
        """))
        let status = try await waitForExit()
        XCTAssertEqual(status, 0)
        XCTAssertTrue(text.contains("renewed"), text)
        XCTAssertTrue(text.contains(#""refreshToken":"""#), text)
        XCTAssertFalse(text.contains("r2"), text)
        XCTAssertFalse(text.contains("the-login"), text)
    }

    func testInterruptedTurnRunsOnceOnTheNextClaudeCredential() async throws {
        let program = try harness(#"""
        # The fallback login is checked before the bot moves to it; a signed-in login can still be refused on a turn.
        if [ "$1" = auth ] && [ "$2" = status ]; then
          echo '{"loggedIn":true}'
          exit 0
        fi
        while IFS= read -r request; do
          login=$(cat "$CLAUDE_CONFIG_DIR/.credentials.json")
          case "$login" in
            *the-login*) token=first; result='{"type":"result","is_error":true,"result":"API Error: 401 OAuth access token has expired."}' ;;
            *next-login*) token=second; result='{"type":"result","is_error":false,"result":"done"}' ;;
            *) exit 1 ;;
          esac
          printf '%s %s\n' "$token" "$request" >> turn-receipts
          printf '%s\n' "$result"
        done
        """#)
        let config = try ServerConfiguration(yaml: """
        data: \(root.path)
        harnesses:
          claude-code: { path: '\(program.path)', profiles: [Second] }
          codex: /bin/false
        plans:
          Team:
            harnesses: [claude-code, claude-code/Second, codex]
            fallback: [codex, claude-code/Second]
        """)
        let hub = try ServerHub(configuration: config, listen: { _, _, _, _ in throw LinkError("not listening") })
        defer { hub.runtime.stopAll() }
        let owner = try hub.add("Ada", plan: "Team")
        hub.access.setOwner(owner, ofBot: bot.id)
        let accounts = ServerLogins(configuration: config, profiles: repository.harnessProfiles)
        let second = try accounts.login(.claudeCode, profile: "Second")
        try Data(#"{"claudeAiOauth":{"accessToken":"next-login","expiresAt":4102444800000}}"#.utf8)
            .write(to: accounts.profiles.accountHome(second).appendingPathComponent(".credentials.json"))
        let state = AgentStorageLayout(workspace: workspace).sessionState(provider: .claudeCode, extendedAccess: false)
        var recovery = AgentTurnRecovery(sessionStateURL: state)
        try recovery.begin()
        var switches: [HarnessProvider] = []
        hub.runtime.onHarnessSwitch = { id, _ in
            if let provider = hub.runtime.runningHarness(for: id) { switches.append(provider) }
        }
        defer { hub.runtime.onHarnessSwitch = nil }
        hub.runtime.start(agent: bot, repository: repository)
        let deadline = ContinuousClock.now + .seconds(15)
        while recovery.hasUnfinishedTurn && !switches.contains(.codex) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(recovery.hasUnfinishedTurn, hub.runtime.snapshot(for: bot.id).detail)
        XCTAssertEqual(switches, [.claudeCode])
        XCTAssertEqual(hub.runtime.runningProfile(for: bot, repository: repository), second.id)
        let receipts = try String(contentsOf: workspace.appendingPathComponent("turn-receipts"), encoding: .utf8)
        let lines = receipts.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1) }
        XCTAssertEqual(lines.compactMap(\.first).map(String.init), ["first", "second"])
        for line in lines {
            let data = Data(try XCTUnwrap(line.last).utf8)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let message = try XCTUnwrap(request["message"] as? [String: Any])
            let content = try XCTUnwrap(message["content"] as? [[String: String]])
            XCTAssertEqual(content.first?["text"]?.contains(AgentWakeReason.runtimeRecovered.eventText), true)
        }
    }

    func testABotOnALoginNobodySignedInToDoesNotStart() async throws {
        try FileManager.default.removeItem(at: logins.profiles.accountHome(try logins.login(.claudeCode, profile: nil))
            .appendingPathComponent(".credentials.json"))
        do {
            _ = try await start(try harness("exit 0"))
            XCTFail("the harness started")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Not logged in: Nobody has signed in to Claude Code on this server. Run: noodlectl harness login claude-code")
        }
    }
}
#endif
