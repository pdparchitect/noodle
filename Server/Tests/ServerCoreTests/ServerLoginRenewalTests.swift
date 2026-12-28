// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
import Foundation
import NoodleCore
import NoodleHarnessExecution
@testable import ServerCore
import XCTest

/// A bot starting on a Codex login due for renewal starts on the renewed one, without holding up the server: the
/// renewal runs Codex itself, whose answers reach noodled's main thread, which must not be waiting meanwhile.
@MainActor final class ServerLoginRenewalTests: XCTestCase {
    /// A Codex whose app server renews a login at once.
    /// Plain sh and its builtins alone, which every system the tests run on has, whatever PATH a harness gets;
    /// methods are matched loosely, as "/" may come escaped.
    private static let renewingCodex = #"""
    #!/bin/sh
    while IFS= read -r line; do
      i=${line#*\"id\":}; i=${i%%[!0-9]*}
      case "$line" in
        *account*read*) printf '{"id":%s,"result":{"account":{"type":"chatgpt","email":"ada@example.com"}}}\n' "$i" ;;
        *initialize*) printf '{"id":%s,"result":{}}\n' "$i" ;;
      esac
    done
    """#

    func testARenewalDueAtStartDoesNotHoldUpTheServer() throws {
        let root = URL(fileURLWithPath: "/tmp/lr-\(UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let codex = root.appendingPathComponent("bin/codex")
        try FileManager.default.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Self.renewingCodex.utf8).write(to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
        let configuration = try ServerConfiguration(yaml: "data: \(root.path)/data\nharnesses:\n  codex: \(codex.path)\n")
        let repository = WorkspaceRepository(rootURL: configuration.data)
        let workspace = repository.directory(for: try repository.createAgent(named: "Alfred", harnessIdentifier: "codex").agent)
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        let account = logins.profiles.accountHome(try logins.login(.codex, profile: nil))
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        // Last renewed a fortnight ago: due.
        try Data(#"{"tokens":{"access_token":"a","refresh_token":"r"},"last_refresh":"2020-01-01T00:00:00Z"}"#.utf8)
            .write(to: account.appendingPathComponent("auth.json"))

        let connection = SandboxedHarnessConnection(workspace: workspace, logins: logins)
        addTeardownBlock { @MainActor in connection.invalidate() }
        let answered = expectation(description: "the start answered")
        let started = Date()
        connection.startHarness(provider: .codex, agentID: UUID(), executablePath: codex.path, extendedAccess: false,
                                appsEnabled: false, sessionID: nil, resumeSession: false, modelIdentifier: nil,
                                effortIdentifier: nil) { _, _ in answered.fulfill() }
        wait(for: [answered], timeout: 25)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "The renewal waited on the main thread it needed")

        // Stopped while its login is renewed, it does not start after.
        try Data(#"{"tokens":{"access_token":"a","refresh_token":"r"},"last_refresh":"2020-01-01T00:00:00Z"}"#.utf8)
            .write(to: account.appendingPathComponent("auth.json"))
        let again = SandboxedHarnessConnection(workspace: workspace, logins: logins)
        addTeardownBlock { @MainActor in again.invalidate() }
        let refused = expectation(description: "the start was called off")
        var said: String?
        again.startHarness(provider: .codex, agentID: UUID(), executablePath: codex.path, extendedAccess: false,
                           appsEnabled: false, sessionID: nil, resumeSession: false, modelIdentifier: nil,
                           effortIdentifier: nil) { _, error in said = error; refused.fulfill() }
        again.stop { _ in }
        wait(for: [refused], timeout: 25)
        XCTAssertEqual(said, "Runtime stopped while it started.")
    }
}
#endif
