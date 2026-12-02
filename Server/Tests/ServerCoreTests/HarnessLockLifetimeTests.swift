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
}
#endif
