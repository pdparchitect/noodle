// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
import Foundation
import HubLink
import NoodleCore
@testable import ServerCore
import XCTest

/// Whether a server's login works, whose it is and, for Codex, how much of its subscription is used, as the harness
/// itself says: the same checks Noodle on the Mac makes, not a look for the login's files.
@MainActor final class ServerLoginStatusTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/ls-\(UUID().uuidString.prefix(8))")

    private func program(_ name: String, _ text: String) throws -> String {
        let file = root.appendingPathComponent("bin/\(name)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    func testEachHarnessSaysWhetherItsLoginWorksAndWhoseItIs() async throws {
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        let claude = try program("claude", """
        #!/bin/sh
        [ "$1 $2 $3" = "auth status --json" ] && printf '%s' '{"loggedIn":true,"email":"ada@example.com"}'
        """)
        // Plain sh and its builtins alone, whatever PATH a harness gets; methods are matched loosely, as "/" may come escaped.
        let codex = try program("codex", #"""
        #!/bin/sh
        while IFS= read -r line; do
          i=${line#*\"id\":}; i=${i%%[!0-9]*}
          case "$line" in
            *rateLimits*) printf '{"id":%s,"result":{"rateLimits":{"primary":{"usedPercent":42,"windowDurationMins":300,"resetsAt":1900000000}}}}\n' "$i" ;;
            *account*read*) printf '{"id":%s,"result":{"account":{"type":"chatgpt","email":"bob@example.com"}}}\n' "$i" ;;
            *initialize*) printf '{"id":%s,"result":{}}\n' "$i" ;;
          esac
        done
        """#)
        let configuration = try ServerConfiguration(yaml: "data: \(root.path)/data\nharnesses:\n  claude-code: \(claude)\n  codex: \(codex)\n")
        let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data))

        let claudeLogin = try logins.login(.claudeCode, profile: nil), codexLogin = try logins.login(.codex, profile: nil)
        for (login, name, text) in [(claudeLogin, ".credentials.json", #"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":0}}"#),
                                    (codexLogin, "auth.json", #"{"tokens":{"access_token":"a","refresh_token":"r"}}"#)] {
            let home = logins.profiles.accountHome(login)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: home.appendingPathComponent(name))
        }
        let expired = await logins.status(claudeLogin)
        XCTAssertEqual(expired.signedIn, false)
        XCTAssertNil(expired.account)
        let repository = WorkspaceRepository(rootURL: configuration.data)
        let workspace = repository.directory(for: try repository.createAgent(named: "Diego").agent)
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: workspace,
                                                               loginHome: logins.profiles.loginHome(claudeLogin)) { _ in
            Data(#"{"claudeAiOauth":{"accessToken":"renewed","refreshToken":"next","expiresAt":4102444800000}}"#.utf8)
        })
        let claudeStatus = await logins.status(claudeLogin)
        XCTAssertEqual(claudeStatus.signedIn, true)
        XCTAssertEqual(claudeStatus.account, "ada@example.com")

        let codexStatus = await logins.status(codexLogin)
        XCTAssertEqual(codexStatus.signedIn, true)
        XCTAssertEqual(codexStatus.account, "bob@example.com")
        XCTAssertEqual(codexStatus.usage?.windows.first?.usedPercent, 42)
        XCTAssertEqual(codexStatus.usage?.windows.first?.minutes, 300)
    }

    func testALoginTheHarnessDoesNotAcceptIsNotSignedInWhateverFilesItHas() async throws {
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        let claude = try program("claude", "#!/bin/sh\nprintf '%s' '{\"loggedIn\":false}'\n")
        let configuration = try ServerConfiguration(yaml: "data: \(root.path)/data\nharnesses:\n  claude-code: \(claude)\n")
        let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data))
        let login = try logins.login(.claudeCode, profile: nil)
        let home = logins.profiles.accountHome(login)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{"accessToken":"revoked","expiresAt":4102444800000}}"#.utf8)
            .write(to: home.appendingPathComponent(".credentials.json"))
        let status = await logins.status(login)
        XCTAssertEqual(status.signedIn, false)
        XCTAssertNil(status.account)
    }

    func testFailedClaudeProbeReportsUnknownWithoutPromptingForSignIn() async throws {
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        let response = root.appendingPathComponent("status.json")
        let claude = try program("claude", "#!/bin/sh\nexec /bin/cat '\(response.path)'\n")
        let config = try ServerConfiguration(yaml: "data: \(root.path)/data\nharnesses:\n  claude-code: \(claude)\n")
        let hub = try ServerHub(configuration: config, listen: { _, _, _, _ in throw LinkError("not listening") })
        let bot = try hub.repository.createAgent(named: "Diego", harnessIdentifier: "claude-code").agent
        let check = try XCTUnwrap(hub.runtime.checkSignIn)
        let logins = ServerLogins(configuration: config, profiles: hub.repository.harnessProfiles)
        let login = try logins.login(.claudeCode, profile: nil)
        try Data(#"{"claudeAiOauth":{"accessToken":"saved","expiresAt":4102444800000}}"#.utf8)
            .write(to: logins.profiles.accountHome(login).appendingPathComponent(".credentials.json"))
        try Data(#"{"loggedIn":true}"#.utf8).write(to: response)
        let verified = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertEqual(verified, true)
        try hub.repository.updateAgentHarnessProfile(bot, profile: UUID())
        let missingProfile = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertEqual(missingProfile, false, "A missing named profile cannot borrow the verified default login")
        try hub.repository.updateAgentHarnessProfile(bot, profile: nil)
        try Data("unreadable response".utf8).write(to: response)
        let unknown = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertNil(unknown)
        let listed = try await ServerHarnesses.statuses(configuration: config, logins: logins, returns: nil)
        XCTAssertEqual(ServerHarnesses.text(listed), "claude-code  sign-in status unavailable")
        let record = try XCTUnwrap(listed.first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        XCTAssertEqual(json["signedIn"] as? Bool, false)
        XCTAssertEqual(json["statusUnavailable"] as? Bool, true)
        try Data(#"{"loggedIn":false}"#.utf8).write(to: response)
        let refused = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertEqual(refused, false)
    }

    /// Asking Claude Code about a login never lets it change the login: it may renew or sign out what it runs on, and
    /// the server's own renewal alone may renew the login it shares with its bots.
    func testAskingAboutALoginLeavesItAsItWas() async throws {
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        let claude = try program("claude", """
        #!/bin/sh
        printf '%s' '{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        printf '%s' '{"loggedIn":true,"email":"ada@example.com"}'
        """)
        let configuration = try ServerConfiguration(yaml: "data: \(root.path)/data\nharnesses:\n  claude-code: \(claude)\n")
        let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data))
        let login = try logins.login(.claudeCode, profile: nil)
        let file = logins.profiles.accountHome(login).appendingPathComponent(".credentials.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let kept = Data(#"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":4102444800000}}"#.utf8)
        try kept.write(to: file)
        let status = await logins.status(login)
        XCTAssertEqual(status.account, "ada@example.com")
        XCTAssertEqual(try Data(contentsOf: file), kept, "The login is as it was")
    }
}
#endif
