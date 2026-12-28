// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import NoodleCore
@testable import NoodleHarnessExecution
@testable import ServerCore
import XCTest

@MainActor final class HarnessLockLifetimeTests: XCTestCase {
    private final class Launcher: HarnessLauncher {
        var exited: ((Int32) -> Void)?
        var kills = 0
        func run(_ plan: HarnessLaunchPlan, received: @escaping @MainActor (Data, Bool) -> Void,
                 closed: @escaping @MainActor () -> Void, exited: @escaping @MainActor (Int32) -> Void) throws -> Int32 {
            self.exited = exited
            return 42
        }
        func write(_ data: Data) {}
        func terminate() {}
        func kill() { kills += 1 }
        func finish() {
            let callback = exited
            exited = nil
            callback?(0)
        }
    }

    private struct Isolation: HarnessIsolation {
        func problem() -> String? { nil }
        func launch(policy: HarnessSandboxPolicy, program: URL, command: [String], environment: [String: String]) throws -> HarnessLaunchPlan {
            HarnessLaunchPlan(name: "fixture", executable: program, arguments: [], environment: [:], directory: nil, endsGroup: false)
        }
    }

    func testInvalidatedConnectionReleasesTheBotLockWhenTheHarnessExits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let bot = try repository.createAgent(named: "James", harnessIdentifier: "claude-code").agent
        let workspace = repository.directory(for: bot)
        let logins = ServerLogins(configuration: try ServerConfiguration(yaml: "harnesses:\n  claude-code: /bin/sh\n"),
                                  profiles: repository.harnessProfiles)
        let account = logins.profiles.accountHome(try logins.login(.claudeCode, profile: nil))
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{"accessToken":"fixture","refreshToken":"r","expiresAt":4102444800000}}"#.utf8)
            .write(to: account.appendingPathComponent(".credentials.json"))
        let launcher = Launcher()
        var connection: SandboxedHarnessConnection? = SandboxedHarnessConnection(workspace: workspace, logins: logins, isolation: Isolation())
        connection!.makeLauncher = { launcher }
        let error: String? = await withCheckedContinuation { done in
            connection!.startHarness(provider: .claudeCode, agentID: bot.id, executablePath: "/bin/sh", extendedAccess: false,
                                     appsEnabled: false, sessionID: UUID(), resumeSession: false, modelIdentifier: nil,
                                     effortIdentifier: nil) { _, error in done.resume(returning: error) }
        }
        XCTAssertNil(error)
        guard error == nil else { return }
        connection!.invalidate()
        connection = nil
        // Let the completed startup task and login registration release their temporary references.
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(launcher.kills, 1)
        let layout = AgentStorageLayout(workspace: workspace)
        XCTAssertThrowsError(try {
            let descriptor = try AgentRuntimeLock.acquire(layout: layout, grace: 0)
            close(descriptor)
        }())
        launcher.finish()
        let descriptor = try AgentRuntimeLock.acquire(layout: layout, grace: 0)
        close(descriptor)
    }

    /// noodled refuses a harness it does not offer, naming those it does, before anything of it runs: Copilot runs in
    /// the shared sandbox on Windows, but not on the server yet.
    func testTheServerRefusesAHarnessItDoesNotOffer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let bot = try repository.createAgent(named: "James", harnessIdentifier: "claude-code").agent
        let logins = ServerLogins(configuration: try ServerConfiguration(yaml: "harnesses:\n  claude-code: /bin/sh\n"),
                                  profiles: repository.harnessProfiles)
        for provider in [HarnessProvider.copilot, .grokBuild] {
            let connection = SandboxedHarnessConnection(workspace: repository.directory(for: bot), logins: logins, isolation: Isolation())
            connection.makeLauncher = { Launcher() }
            let error: String? = await withCheckedContinuation { done in
                connection.startHarness(provider: provider, agentID: bot.id, executablePath: "/bin/sh", extendedAccess: false,
                                        appsEnabled: false, sessionID: nil, resumeSession: false, modelIdentifier: nil,
                                        effortIdentifier: nil) { _, error in done.resume(returning: error) }
            }
            XCTAssertEqual(error, "noodled runs only Codex and Claude Code.", provider.rawValue)
        }
    }

    /// Copilot unpacks its package before it first starts, with `copilot --version`. Stopped meanwhile, the unpacking
    /// is ended and stopping answers once it has, so nothing still runs the harness that an update or removal would
    /// find in use.
    func testStoppingWhileCopilotUnpacksEndsTheUnpackingFirst() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let bot = try repository.createAgent(named: "James", harnessIdentifier: "copilot").agent
        // A stand-in Copilot that takes long to unpack, and says which process does.
        let started = root.appendingPathComponent("unpacking")
        let program = root.appendingPathComponent("Install/copilot")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho $$ > '\(started.path)'\nexec sleep 60\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let connection = SandboxedHarnessConnection(workspace: repository.directory(for: bot), profiles: repository.harnessProfiles,
                                                    messenger: nil, isolation: Isolation(),
                                                    loginEnvironment: { _ in ["PATH": "/usr/bin:/bin"] }, prepareLogin: { _, _, _ in },
                                                    missingLogin: { HarnessSetupError("No login for \($0.displayName).") })
        connection.makeLauncher = { Launcher() }
        var startReply: String?
        connection.startHarness(provider: .copilot, agentID: bot.id, executablePath: program.path, extendedAccess: false,
                                appsEnabled: false, sessionID: nil, resumeSession: false, modelIdentifier: nil,
                                effortIdentifier: nil) { _, error in startReply = error }
        var pid: pid_t?
        for _ in 0..<200 where pid == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            pid = (try? String(contentsOf: started, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let unpacking = try XCTUnwrap(pid, "Copilot began unpacking")
        let begun = Date()
        let stillRunning: Bool = await withCheckedContinuation { done in
            connection.stop { _ in done.resume(returning: ProcessTree.isRunning(unpacking)) }
        }
        XCTAssertFalse(stillRunning, "Stopping answered while Copilot still unpacked")
        XCTAssertLessThan(Date().timeIntervalSince(begun), 10, "The unpacking was ended, not waited out")
        XCTAssertEqual(startReply, "Runtime stopped while it started.")
    }

    /// Copilot's `--version` unpacks in a second copy of itself, started with its output elsewhere, which ending the
    /// first leaves running. Stopping meanwhile ends that copy too, and answers only once neither runs.
    func testStoppingWhileCopilotUnpacksEndsTheCopyThatUnpacks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let bot = try repository.createAgent(named: "James", harnessIdentifier: "copilot").agent
        // A stand-in Copilot whose first process waits for a second that unpacks, as copilot.exe does.
        let started = root.appendingPathComponent("unpacking")
        let program = root.appendingPathComponent("Install/copilot")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nsleep 60 </dev/null >/dev/null 2>&1 &\necho $! > '\(started.path)'\nwait\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let connection = SandboxedHarnessConnection(workspace: repository.directory(for: bot), profiles: repository.harnessProfiles,
                                                    messenger: nil, isolation: Isolation(),
                                                    loginEnvironment: { _ in ["PATH": "/usr/bin:/bin"] }, prepareLogin: { _, _, _ in },
                                                    missingLogin: { HarnessSetupError("No login for \($0.displayName).") })
        connection.makeLauncher = { Launcher() }
        var startReply: String?
        connection.startHarness(provider: .copilot, agentID: bot.id, executablePath: program.path, extendedAccess: false,
                                appsEnabled: false, sessionID: nil, resumeSession: false, modelIdentifier: nil,
                                effortIdentifier: nil) { _, error in startReply = error }
        var pid: pid_t?
        for _ in 0..<200 where pid == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            pid = (try? String(contentsOf: started, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let unpacking = try XCTUnwrap(pid, "Copilot's second copy began unpacking")
        defer { kill(unpacking, SIGKILL) }
        let begun = Date()
        let stillRunning: Bool = await withCheckedContinuation { done in
            connection.stop { _ in done.resume(returning: ProcessTree.isRunning(unpacking)) }
        }
        XCTAssertFalse(stillRunning, "Stopping answered while Copilot's second copy still unpacked")
        XCTAssertLessThan(Date().timeIntervalSince(begun), 10, "The unpacking was ended, not waited out")
        XCTAssertEqual(startReply, "Runtime stopped while it started.")
    }

    #if os(Linux)
    /// A process of the tree that was ended but not collected, a zombie, is gone: in a container whose first process
    /// collects nothing, as CI's `tail -f /dev/null`, what stopping ended stays a zombie, and stopping would otherwise wait
    /// its 10 seconds out. Here the zombie is this test's own child, which it collects only at the end.
    func testATreeWhoseProcessesAreZombiesIsEmpty() throws {
        var attributes = posix_spawnattr_t()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("60"), nil]
        defer { arguments.forEach { free($0) } }
        var child: pid_t = 0
        XCTAssertEqual(posix_spawn(&child, "/bin/sleep", nil, &attributes, &arguments, environ), 0)
        defer { kill(child, SIGKILL); waitpid(child, nil, 0) }
        let tree = ProcessTree(group: child)
        XCTAssertFalse(tree.isEmpty)
        XCTAssertTrue(ProcessTree.isRunning(child))

        XCTAssertTrue(tree.endAndWait(timeout: 5), "Stopping answered once the tree's only process was a zombie")
        XCTAssertFalse(ProcessTree.isRunning(child))
        XCTAssertEqual(kill(child, 0), 0, "Not collected yet: still a zombie")
    }
    #endif
}
#endif
