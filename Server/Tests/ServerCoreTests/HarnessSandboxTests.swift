// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
@testable import NoodleHarnessExecution
@testable import ServerCore
import TrustedFiles
import XCTest

/// What bubblewrap is told: a bot's harness sees the system, its own workspace to write in, its package to read,
/// and the harness's installation, and nothing else of the server's data or the admin's home.
final class HarnessSandboxTests: XCTestCase {
    #if os(Linux)
    func testSetupNeverMountsThePrivateDownloadButTheDaemonChecksItsMessenger() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorder = folder.appendingPathComponent("record")
        let arguments = folder.appendingPathComponent("record.args")
        try Data("#!/bin/sh\npwd -P > \"$0.cwd\"\nprintf '%s\\n' \"$@\" > \"$0.args\"\n".utf8).write(to: recorder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recorder.path)
        let sandbox = HarnessSandbox(bubblewrap: recorder)
        let previous = HarnessSandbox.messengerForTests
        defer { HarnessSandbox.messengerForTests = previous }
        HarnessSandbox.messengerForTests = folder.appendingPathComponent("noodled")
        XCTAssertNil(LiveSetupSystem.preflight(sandbox))
        let setup = try String(contentsOf: arguments, encoding: .utf8)
        XCTAssertTrue(setup.contains("--unshare-user\n"))
        XCTAssertFalse(setup.contains(folder.path))
        HarnessSandbox.messengerForTests = URL(fileURLWithPath: "/usr/local/bin/noodled")
        XCTAssertNil(sandbox.problem())
        let cwd = try String(contentsOf: folder.appendingPathComponent("record.cwd"), encoding: .utf8)
        XCTAssertEqual(cwd, "/\n")
        XCTAssertTrue(try String(contentsOf: arguments, encoding: .utf8).contains("--ro-bind\n/usr/local/bin\n/usr/local/bin\n"))
    }

    func testUnconfinedUbuntuProbeExplainsTheDaemonProfileAndWarnsOnlyInTheCLI() {
        let detail = "bwrap: setting up uid map: Permission denied"
        let failure = HarnessSandbox.failure(detail, restricted: true, unconfined: true, container: false)
        XCTAssertTrue(failure.message.contains(detail))
        XCTAssertTrue(failure.message.contains("noodled.apparmor"))
        XCTAssertTrue(failure.message.contains("/usr/local/bin/noodled"))
        XCTAssertFalse(failure.message.contains("container"))
        let check = ServerAdminCommands.sandboxCheck(failure)
        XCTAssertNil(check.problem)
        XCTAssertTrue(check.notice?.contains("noodlectl cannot verify") == true)
    }

    /// An update that leaves out the call helper says so, but only where a bot could call at all.
    func testAServerWhoseBotsCannotCallSaysWhy() throws {
        func notice(_ harnesses: [HarnessProvider], helper: Bool, opus: Bool) -> String? {
            LinuxCallMedia.notice(for: harnesses, helper: helper ? .success(data) : .failure(CocoaError(.fileNoSuchFile)), opus: opus)
        }
        XCTAssertNil(notice([.codex], helper: true, opus: true))
        XCTAssertNil(notice([.claudeCode], helper: false, opus: false), "It has no voice")
        XCTAssertTrue(notice([.claudeCode, .codex], helper: false, opus: true)?.contains("webrtc-helper is missing") == true)
        XCTAssertTrue(notice([.codex], helper: false, opus: false)?.contains("webrtc-helper is missing") == true)
        XCTAssertTrue(notice([.codex], helper: true, opus: false)?.contains("libopus0") == true)
        let open = FileManager.default.temporaryDirectory.appendingPathComponent("webrtc-helper-\(UUID())")
        defer { try? FileManager.default.removeItem(at: open) }
        try Data().write(to: open)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: open.path)
        let others = LinuxCallMedia.notice(for: [.codex], helper: Result { try TrustedFile.check(open, service: "noodled"); return open }, opus: true)
        XCTAssertTrue(others?.contains("other accounts can change it") == true, others ?? "nothing said")
    }

    func testBlockedContainerAndUnrelatedFailuresRemainErrorsEvenWithTheHostSetting() {
        let detail = "bwrap: setting up uid map: Permission denied"
        for failure in [
            HarnessSandbox.failure(detail, restricted: true, unconfined: true, container: true),
            HarnessSandbox.failure(detail, restricted: false, unconfined: true, container: false),
            HarnessSandbox.failure(detail, restricted: true, unconfined: false, container: false),
            HarnessSandbox.failure("bwrap: Creating new namespace failed: Operation not permitted",
                                   restricted: true, unconfined: true, container: false)
        ] {
            XCTAssertTrue(failure.message.contains("container"))
            XCTAssertFalse(failure.message.contains("AppArmor"))
            let check = ServerAdminCommands.sandboxCheck(failure)
            XCTAssertEqual(check.problem, failure.message)
            XCTAssertNil(check.notice)
        }
    }
    #endif

    private let data = URL(fileURLWithPath: "/var/lib/noodled")
    private var workspace: URL { data.appendingPathComponent("Agents/0a/workspace") }
    private var package: URL { data.appendingPathComponent("Agents/0a") }

    private func arguments(program: String = "/home/admin/.local/share/claude/versions/2.1.0") -> [String] {
        let program = URL(fileURLWithPath: program)
        return try! HarnessSandbox().arguments(policy: HarnessSandbox.policy(workspace: workspace, program: program), program: program,
                                               command: ["-p", "--verbose"], environment: ["HOME": "/home/x", "A": "1"])
    }

    /// Each `flag source destination` triple, as bubblewrap reads them.
    private func mounts(_ flag: String, in arguments: [String]) -> [String] {
        arguments.indices.dropLast(2).filter { arguments[$0] == flag }.map { arguments[$0 + 1] }
    }

    func testOnlyTheWorkspaceIsWritable() {
        let arguments = arguments()
        XCTAssertEqual(mounts("--bind", in: arguments), [workspace.path])
        XCTAssertTrue(mounts("--ro-bind", in: arguments).contains(package.path))
        let everything = mounts("--bind", in: arguments) + mounts("--ro-bind", in: arguments) + mounts("--ro-bind-try", in: arguments)
        XCTAssertFalse(everything.contains { data.path.hasPrefix($0) || $0 == data.path }, "the server's data is out of sight")
        XCTAssertFalse(everything.contains { $0 == "/" || $0 == "/home" || $0 == "/root" || $0 == "/var" })
    }

    /// Shared folders are mounted as the policy says, the workspace last so it stays writable inside the
    /// read-only package, and a silo bubblewrap cannot keep is refused rather than left open.
    func testSharedFoldersFollowThePolicyAndTheSiloIsRefused() throws {
        let program = URL(fileURLWithPath: "/usr/local/bin/codex")
        var policy = HarnessSandbox.policy(workspace: workspace, program: program)
        policy.folders = [AgentFolder(path: "/srv/shared", writable: true), AgentFolder(path: "/srv/docs", writable: false)]
        let arguments = try HarnessSandbox().arguments(policy: policy, program: program, command: [], environment: [:])
        XCTAssertEqual(mounts("--bind", in: arguments), ["/srv/shared", workspace.path])
        XCTAssertTrue(mounts("--ro-bind", in: arguments).contains("/srv/docs"))
        policy.egressPort = 4000
        XCTAssertThrowsError(try HarnessSandbox().arguments(policy: policy, program: program, command: [], environment: [:]))
    }

    /// The installation is the program's folder, or the folder above a `bin`, read-only.
    func testTheHarnessInstallationIsReadOnly() {
        XCTAssertTrue(mounts("--ro-bind", in: arguments()).contains("/home/admin/.local/share/claude/versions"))
        let npm = arguments(program: "/opt/node/lib/node_modules/@openai/codex/bin/codex.js")
        XCTAssertTrue(mounts("--ro-bind", in: npm).contains("/opt/node/lib/node_modules/@openai/codex"))
    }

    func testTheHarnessRunsAloneInItsWorkspaceWithOnlyItsEnvironment() throws {
        let arguments = arguments()
        for flag in ["--unshare-all", "--share-net", "--die-with-parent", "--new-session", "--clearenv"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        let chdir = try XCTUnwrap(arguments.firstIndex(of: "--chdir"))
        XCTAssertEqual(arguments[chdir + 1], workspace.path)
        let setenv = arguments.indices.dropLast(2).filter { arguments[$0] == "--setenv" }.map { "\(arguments[$0 + 1])=\(arguments[$0 + 2])" }
        XCTAssertEqual(setenv, ["A=1", "HOME=/home/x"])
        let separator = try XCTUnwrap(arguments.firstIndex(of: "--"))
        XCTAssertEqual(Array(arguments[(separator + 1)...]), ["/home/admin/.local/share/claude/versions/2.1.0", "-p", "--verbose"])
    }

    /// Claude Code runs with its own sandbox off, since bubblewrap is around it, and without updating itself;
    /// both harnesses keep their settings and logins in the bot's private home.
    func testEachHarnessKeepsItsAccountInTheBotsPrivateHome() throws {
        let session = UUID()
        let claude = try HarnessSandbox.command(provider: .claudeCode, workspace: workspace, sessionID: session,
                                                resumeSession: false, model: nil, effort: nil)
        let home = workspace.appendingPathComponent(".noodle/home").path
        XCTAssertEqual(claude.environment["HOME"], home)
        XCTAssertEqual(claude.environment["CLAUDE_CONFIG_DIR"], home + "/.claude")
        XCTAssertEqual(claude.environment["DISABLE_AUTOUPDATER"], "1")
        XCTAssertEqual(claude.environment["CLAUDE_CODE_ENTRYPOINT"], "noodle")
        XCTAssertEqual(claude.environment["NOODLE_WORKSPACE"], workspace.path)
        XCTAssertTrue(claude.arguments.contains(session.uuidString.lowercased()))
        let settings = try XCTUnwrap(claude.arguments.firstIndex(of: "--settings"))
        XCTAssertTrue(claude.arguments[settings + 1].contains("\"sandbox\":{\"enabled\":false}"))

        let codex = try HarnessSandbox.command(provider: .codex, workspace: workspace, sessionID: nil,
                                               resumeSession: false, model: nil, effort: nil)
        XCTAssertEqual(codex.environment["HOME"], home)
        XCTAssertEqual(codex.environment["CODEX_HOME"], home + "/.codex")
        XCTAssertEqual(codex.arguments, ["app-server", "-c", "analytics.enabled=false", "-c", "features.plugins=false",
                                         "-c", "features.remote_plugin=false", "-c", "features.memories=false",
                                         "--disable", "apps"])

        XCTAssertThrowsError(try HarnessSandbox.command(provider: .fx, workspace: workspace, sessionID: nil,
                                                        resumeSession: false, model: nil, effort: nil))
    }

    /// Grok Build runs as the Mac's Agent Host runs it: over ACP without leading other agents, its model and effort as
    /// arguments, its memory, cloud agents and feedback to xAI off, its login in the bot's private home, and its own
    /// sandbox off, as Noodle's restricted bots run it on a Mac: the bot is already in Noodle's.
    func testGrokBuildRunsAsOnAMacWithItsOwnSandboxOff() throws {
        let grok = try HarnessSandbox.command(provider: .grokBuild, workspace: workspace, sessionID: UUID(), resumeSession: true,
                                              model: "grok-build", effort: "high")
        let home = workspace.appendingPathComponent(".noodle/home").path
        XCTAssertEqual(grok.arguments, ["agent", "--no-leader", "--model", "grok-build", "--reasoning-effort", "high", "stdio"])
        XCTAssertEqual(grok.environment["HOME"], home)
        XCTAssertEqual(grok.environment["GROK_HOME"], home + "/.grok")
        XCTAssertEqual(grok.environment["GROK_SANDBOX"], "off")
        XCTAssertEqual(grok.environment["GROK_DISABLE_AUTOUPDATER"], "1")
        for (key, value) in GrokProtocol.environment { XCTAssertEqual(grok.environment[key], value, key) }
        XCTAssertEqual(grok.environment["DISABLE_TELEMETRY"], "1")
        XCTAssertEqual(try HarnessSandbox.command(provider: .grokBuild, workspace: workspace, sessionID: nil, resumeSession: false,
                                                  model: nil, effort: nil).arguments, ["agent", "--no-leader", "stdio"])
        XCTAssertThrowsError(try HarnessSandbox.command(provider: .grokBuild, workspace: workspace, sessionID: nil, resumeSession: false,
                                                        model: nil, effort: "max"), "Grok Build has no such effort.")
        XCTAssertThrowsError(try HarnessSandbox.command(provider: .grokBuild, workspace: workspace, sessionID: nil, resumeSession: false,
                                                        model: "--yolo", effort: nil), "Not a model name.")
    }

    /// Devin runs as the Mac's Agent Host runs it, over ACP in its own process, its model chosen in the session.
    func testDevinRunsAsOnAMac() throws {
        let devin = try HarnessSandbox.command(provider: .devin, workspace: workspace, sessionID: UUID(), resumeSession: true,
                                               model: "swe-1-5", effort: nil)
        XCTAssertEqual(devin.arguments, ["acp", "--process-model", "in-process"])
        XCTAssertEqual(devin.environment["HOME"], workspace.appendingPathComponent(".noodle/home").path)
        XCTAssertEqual(devin.environment["DO_NOT_TRACK"], "1")
        XCTAssertThrowsError(try HarnessSandbox.command(provider: .devin, workspace: workspace, sessionID: nil, resumeSession: false,
                                                        model: nil, effort: "high"), "Devin takes no effort.")
    }

    /// Antigravity runs as the Mac's Agent Host runs it: headless, resuming its own conversation, never updating itself.
    func testAntigravityRunsAsOnAMac() throws {
        let session = UUID()
        let resumed = try HarnessSandbox.command(provider: .antigravity, workspace: workspace, sessionID: session, resumeSession: true,
                                                 model: "gemini-3-pro", effort: nil)
        XCTAssertEqual(resumed.arguments, try AntigravityProtocol.launchArguments(conversationID: session, model: "gemini-3-pro"))
        XCTAssertEqual(resumed.environment["AGY_CLI_DISABLE_AUTO_UPDATE"], "true")
        XCTAssertEqual(try HarnessSandbox.command(provider: .antigravity, workspace: workspace, sessionID: session, resumeSession: false,
                                                  model: nil, effort: nil).arguments,
                       try AntigravityProtocol.launchArguments(conversationID: nil, model: nil))
        XCTAssertThrowsError(try HarnessSandbox.command(provider: .antigravity, workspace: workspace, sessionID: nil, resumeSession: false,
                                                        model: nil, effort: "high"), "Antigravity takes no effort.")
    }

    /// Muse Code runs as the Mac's Agent Host runs it, with its own sandbox off, its login in a file in the bot's home
    /// and its sessions in the bot's own storage.
    func testMuseCodeRunsAsOnAMacWithItsOwnSandboxOff() throws {
        let muse = try HarnessSandbox.command(provider: .muse, workspace: workspace, sessionID: nil, resumeSession: false,
                                              model: "muse-1", effort: "high")
        XCTAssertEqual(muse.arguments, ["serve", "--disable-sandbox", "--trust-workspace", "--contributor-mode", "off"])
        let home = workspace.appendingPathComponent(".noodle/home")
        for (key, value) in MuseProtocol.botEnvironment(home: home, workspace: workspace) { XCTAssertEqual(muse.environment[key], value, key) }
        XCTAssertEqual(muse.environment["TBH_DISABLE_TELEMETRY"], "1")
        XCTAssertThrowsError(try HarnessSandbox.command(provider: .muse, workspace: workspace, sessionID: nil, resumeSession: false,
                                                        model: nil, effort: "huge"), "Muse Code has no such effort.")
    }

    /// noodled runs what Noodle runs on Linux, wherever it runs.
    func testNoodledRunsWhatNoodleRunsOnLinux() {
        XCTAssertEqual(ServerConfiguration.supported, [.codex, .claudeCode])
    }

    /// Copilot runs as the Mac's Agent Host runs it: over ACP, without the account's session history or GitHub's own
    /// servers, never updating itself, its login in the bot's private home, and its package, unpacked once outside the
    /// sandbox, read where it is.
    func testCopilotRunsAsOnAMac() throws {
        let package = data.appendingPathComponent("Caches/copilot/pkg/linux-x64/1.0.129")
        let copilot = try HarnessSandbox.command(provider: .copilot, workspace: workspace, sessionID: UUID(), resumeSession: true,
                                                 model: "gpt-5", effort: nil, package: package)
        let home = workspace.appendingPathComponent(".noodle/home").path
        XCTAssertEqual(copilot.arguments, ["--acp", "--sync-session=off", "--disable-builtin-mcps"])
        XCTAssertEqual(copilot.environment["HOME"], home)
        XCTAssertEqual(copilot.environment["COPILOT_HOME"], home + "/.copilot")
        XCTAssertEqual(copilot.environment["COPILOT_AUTO_UPDATE"], "false")
        XCTAssertEqual(copilot.environment["COPILOT_CLI_DIST_DIR"], package.path)
        XCTAssertEqual(copilot.environment["COPILOT_TELEMETRY_DISABLED"], "true")
        XCTAssertThrowsError(try HarnessSandbox.command(provider: .copilot, workspace: workspace, sessionID: nil, resumeSession: false,
                                                        model: nil, effort: "high"), "Copilot takes no effort.")

        let program = URL(fileURLWithPath: "/opt/copilot/copilot")
        let arguments = try HarnessSandbox().arguments(policy: HarnessSandbox.policy(workspace: workspace, program: program, package: package),
                                                       program: program, command: copilot.arguments, environment: copilot.environment)
        XCTAssertTrue(mounts("--ro-bind", in: arguments).contains(package.path))
        XCTAssertFalse(mounts("--bind", in: arguments).contains(package.path), "No bot may change what another runs.")
    }

    /// Both harnesses are told not to report usage or errors back to their makers.
    func testEachHarnessRunsWithItsReportingOff() throws {
        let claude = try HarnessSandbox.command(provider: .claudeCode, workspace: workspace, sessionID: UUID(),
                                                resumeSession: false, model: nil, effort: nil)
        XCTAssertEqual(claude.environment["DO_NOT_TRACK"], "1")
        XCTAssertEqual(claude.environment["DISABLE_TELEMETRY"], "1")
        XCTAssertEqual(claude.environment["DISABLE_ERROR_REPORTING"], "1")
        let codex = try HarnessSandbox.command(provider: .codex, workspace: workspace, sessionID: nil,
                                               resumeSession: false, model: nil, effort: nil)
        XCTAssertEqual(codex.environment["DO_NOT_TRACK"], "1")
        XCTAssertTrue(codex.arguments.joined(separator: " ").contains("-c analytics.enabled=false"))
    }

    /// How Swift reports a crash is the admin's to choose, for the server and the messengers its bots run, which are
    /// noodled too; nothing else of the server's environment reaches a bot.
    func testSwiftsCrashReportsFollowTheServersSetting() throws {
        let set = try HarnessSandbox.command(provider: .claudeCode, workspace: workspace, sessionID: UUID(), resumeSession: false,
                                             model: nil, effort: nil, inherited: ["SWIFT_BACKTRACE": "enable=no", "API_KEY": "secret"])
        XCTAssertEqual(set.environment["SWIFT_BACKTRACE"], "enable=no")
        XCTAssertNil(set.environment["API_KEY"])
        let unset = try HarnessSandbox.command(provider: .codex, workspace: workspace, sessionID: nil, resumeSession: false,
                                               model: nil, effort: nil, inherited: [:])
        XCTAssertNil(unset.environment["SWIFT_BACKTRACE"])
    }
}
