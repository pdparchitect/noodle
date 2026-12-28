// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
import Foundation
import NoodleCore
@testable import NoodleHarnessExecution
@testable import ServerCore
import XCTest

/// Where noodled keeps its bots so the kernel holds them to the file's limits: all of them in one group with the
/// server's limits, and each person's in a group of their own inside it with their plan's, which can only be
/// tighter. Most of this runs against a folder laid out like the server's own control group; one test needs a
/// real one that systemd delegated, and is skipped elsewhere.
final class BotGroupsTests: XCTestCase {
    private var root: URL!
    private let ada = UUID()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-groups-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, contents) in [("cgroup.controllers", "cpu io memory pids\n"), ("cgroup.subtree_control", ""), ("cgroup.procs", "")] {
            try Data(contents.utf8).write(to: root.appendingPathComponent(name))
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func read(_ path: String) -> String? {
        (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testTheServerStepsAsideAndItsBotsShareItsLimits() throws {
        let groups = BotGroups(root: root, memory: 16 << 30)
        XCTAssertNil(groups.problem())
        try groups.prepare(limits: ResourceLimits(memory: .share(75), processes: 4096))
        // A group holding processes cannot also limit groups inside it, so the server moves to one of its own.
        XCTAssertEqual(read("server/cgroup.procs"), "\(getpid())")
        XCTAssertEqual(read("cgroup.subtree_control"), "+memory +pids")
        XCTAssertEqual(read("bots/memory.max"), "\(UInt64(12) << 30)")
        XCTAssertEqual(read("bots/pids.max"), "4096")
        XCTAssertEqual(read("bots/cgroup.subtree_control"), "+memory +pids")
    }

    func testEachPersonsBotsShareTheirPlansLimits() throws {
        let groups = BotGroups(root: root, memory: 16 << 30)
        try groups.prepare(limits: nil)
        XCTAssertEqual(read("bots/memory.max"), "max")
        XCTAssertEqual(read("bots/pids.max"), "max")
        let group = try groups.group(forPerson: ada, limits: ResourceLimits(memory: .bytes(8 << 30), processes: 512))
        XCTAssertEqual(group, root.appendingPathComponent("bots/\(ada.uuidString.lowercased())", isDirectory: true))
        XCTAssertEqual(read("bots/\(ada.uuidString.lowercased())/memory.max"), "\(8 << 30)")
        XCTAssertEqual(read("bots/\(ada.uuidString.lowercased())/pids.max"), "512")
        // A plan that drops its limits frees its people's bots at their next start.
        _ = try groups.group(forPerson: ada, limits: nil)
        XCTAssertEqual(read("bots/\(ada.uuidString.lowercased())/memory.max"), "max")
        XCTAssertEqual(read("bots/\(ada.uuidString.lowercased())/pids.max"), "max")
    }

    func testRetryAppliesBothLimitsAndRestoresSwapWhenTheMemoryLimitIsRemoved() throws {
        let groups = BotGroups(root: root, memory: 16 << 30)
        try groups.prepare(limits: nil)
        let group = try groups.group(forPerson: ada, limits: nil)
        let swap = group.appendingPathComponent("memory.swap.max")
        try Data("max".utf8).write(to: swap)
        let pids = group.appendingPathComponent("pids.max")
        try FileManager.default.removeItem(at: pids)
        try FileManager.default.createDirectory(at: pids, withIntermediateDirectories: false)
        let limits = ResourceLimits(memory: .share(25), processes: 100)
        XCTAssertThrowsError(try groups.group(forPerson: ada, limits: limits)) { error in
            XCTAssertTrue(error.localizedDescription.contains(pids.path))
        }
        try FileManager.default.removeItem(at: pids)
        XCTAssertEqual(try groups.group(forPerson: ada, limits: limits), group)
        XCTAssertEqual(read("bots/\(ada.uuidString.lowercased())/memory.max"), "\(UInt64(4) << 30)")
        XCTAssertEqual(read("bots/\(ada.uuidString.lowercased())/pids.max"), "100")
        XCTAssertEqual(try String(contentsOf: swap, encoding: .utf8), "0")
        _ = try groups.group(forPerson: ada, limits: ResourceLimits(processes: 100))
        XCTAssertEqual(try String(contentsOf: swap, encoding: .utf8), "max")
        XCTAssertEqual(read("bots/\(ada.uuidString.lowercased())/pids.max"), "100")
    }

    /// In a person's own session every group is theirs to write, delegated or not; systemd, which may undo what it
    /// was not told about, says which.
    func testAServiceSystemdDidNotDelegateItsGroupToIsNamed() throws {
        let service = root.appendingPathComponent("noodled.service", isDirectory: true)
        try FileManager.default.createDirectory(at: service, withIntermediateDirectories: true)
        for (name, contents) in [("cgroup.controllers", "memory pids\n"), ("cgroup.subtree_control", ""), ("cgroup.procs", "")] {
            try Data(contents.utf8).write(to: service.appendingPathComponent(name))
        }
        var asked: [String] = []
        let undelegated = BotGroups(root: service, memory: 1 << 30) { unit in asked.append(unit); return false }
        let problem = try XCTUnwrap(undelegated.problem())
        XCTAssertTrue(problem.contains("Delegate="), problem)
        XCTAssertEqual(asked, ["noodled.service"])
        XCTAssertNil(BotGroups(root: service, memory: 1 << 30) { _ in true }.problem())
        // A group that is no unit's, such as a container's own, is not asked about.
        XCTAssertNil(BotGroups(root: root, memory: 1 << 30) { _ in XCTFail("asked"); return false }.problem())
    }

    func testAGroupWithoutTheMemoryOrProcessControllersIsNamed() throws {
        try Data("cpu io\n".utf8).write(to: root.appendingPathComponent("cgroup.controllers"))
        let problem = try XCTUnwrap(BotGroups(root: root, memory: 1 << 30).problem())
        XCTAssertTrue(problem.contains("Delegate=memory pids"), problem)
    }

    #if os(Linux)
    /// The real thing, where systemd delegated a group to these tests: a bot's processes are in its person's group,
    /// counted against their plan's limit. Run the test runner alone in such a group, as
    /// `systemd-run --user --scope -p Delegate=yes .../ServerCoreTests-test-runner ServerCoreTests.BotGroupsTests`.
    @MainActor func testTheKernelHoldsABotToItsPersonsLimits() async throws {
        guard let groups = BotGroups.current(), groups.problem() == nil else {
            throw XCTSkip("These tests are not in a control group systemd delegated to them.")
        }
        try groups.prepare(limits: nil)
        let group = try groups.group(forPerson: ada, limits: ResourceLimits(processes: 12))
        if let problem = PlatformHarnessIsolation().problem() { throw XCTSkip(problem) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = WorkspaceRepository(rootURL: home)
        let workspace = repository.directory(for: try repository.createAgent(named: "Alfred", harnessIdentifier: "claude-code").agent)
        let logins = ServerLogins(configuration: try ServerConfiguration(yaml: "harnesses:\n  claude-code: /bin/sh\n"),
                                  profiles: repository.harnessProfiles)
        let account = logins.profiles.accountHome(try logins.login(.claudeCode, profile: nil))
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{"accessToken":"t","refreshToken":"r","expiresAt":4102444800000}}"#.utf8)
            .write(to: account.appendingPathComponent(".credentials.json"))
        let program = home.appendingPathComponent("Install/claude/claude")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho ready\nread line\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        var output = Data(), exited: Int32?
        let connection = SandboxedHarnessConnection(workspace: workspace, logins: logins, profileOverride: nil,
                                                    isolation: HarnessSandbox(group: group))
        connection.onData = { data, _ in output.append(data) }
        connection.onExit = { exited = $0 }
        defer { connection.invalidate() }
        let failure: String? = await withCheckedContinuation { continuation in
            connection.startHarness(provider: .claudeCode, agentID: UUID(), executablePath: program.path, extendedAccess: false,
                                    appsEnabled: false, sessionID: UUID(), resumeSession: false, modelIdentifier: nil,
                                    effortIdentifier: nil) { _, error in continuation.resume(returning: error) }
        }
        XCTAssertNil(failure)
        let deadline = Date().addingTimeInterval(20)
        while !String(decoding: output, as: UTF8.self).contains("ready"), exited == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        // The kernel counts the bot's processes, bubblewrap's and its harness's, against its person's limit.
        func value(_ name: String) throws -> String {
            try String(contentsOf: group.appendingPathComponent(name), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        XCTAssertEqual(try value("pids.max"), "12")
        XCTAssertGreaterThanOrEqual(Int(try value("pids.current")) ?? 0, 3)
        XCTAssertFalse(try value("cgroup.procs").isEmpty)
        connection.write(Data("done\n".utf8))
        while exited == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(exited, 0)
    }
    #endif
}
#endif
