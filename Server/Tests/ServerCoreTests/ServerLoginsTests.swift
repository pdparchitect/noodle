// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
@testable import NoodleHarnessExecution
@testable import ServerCore
import XCTest

/// Each harness, and each of its profiles, has one login on the server, signed in with `noodlectl harness login`.
/// A bot works on its own copy of the login its plan lends it.
final class ServerLoginsTests: XCTestCase {
    private var root: URL!
    private var logins: ServerLogins!
    private var workspace: URL { root.appendingPathComponent("Agents/bot/workspace") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        try FileManager.default.createDirectory(at: AgentStorageLayout(workspace: workspace).runtime, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: root))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private let configuration = try! ServerConfiguration(yaml: """
    harnesses:
      claude-code:
        path: /opt/claude/bin/claude
        profiles: [Work]
      codex: /usr/local/bin/codex
    """)

    /// What `noodlectl harness login` signs in, as the harness keeps it in the login's own folder.
    private func signIn(_ provider: HarnessProvider, profile: String? = nil) throws {
        let login = try logins.login(provider, profile: profile)
        let account = logins.profiles.accountHome(login)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        switch provider {
        case .claudeCode:
            try Data(#"{"claudeAiOauth":{"accessToken":"token-\#(profile ?? "default")","refreshToken":"r","expiresAt":4102444800000}}"#.utf8)
                .write(to: account.appendingPathComponent(".credentials.json"))
        default:
            try Data(#"{"tokens":{"access_token":"a","refresh_token":"r"}}"#.utf8).write(to: account.appendingPathComponent("auth.json"))
        }
    }

    func testABotWorksOnItsOwnCopyOfItsLogin() throws {
        try signIn(.claudeCode, profile: "Work")
        try logins.prepare(.claudeCode, login: try logins.login(.claudeCode, profile: "Work"), workspace: workspace)
        let copy = try String(contentsOf: workspace.appendingPathComponent(".noodle/home/.claude/.credentials.json"), encoding: .utf8)
        XCTAssertTrue(copy.contains("token-Work"), copy)

        try signIn(.codex)
        try logins.prepare(.codex, login: try logins.login(.codex, profile: nil), workspace: workspace)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.appendingPathComponent(".noodle/home/.codex/auth.json").path))
        let settings = try String(contentsOf: workspace.appendingPathComponent(".noodle/home/.codex/config.toml"), encoding: .utf8)
        XCTAssertTrue(settings.contains("cli_auth_credentials_store = \"file\""), settings)
    }

    /// A bot's copy of its login holds no refresh token, so a copy taken from the bot works only until its access
    /// token expires. The login keeps it, so the server renews the login itself and the bot gets the new access token.
    func testABotsCopyHoldsNoRefreshTokenAndTheServerRenewsItsLogin() throws {
        #if os(Windows)
        throw XCTSkip("noodled cannot renew a login itself on Windows yet, so bots there keep the refresh token.")
        #else
        func fields(_ file: URL, _ object: String) throws -> [String: Any] {
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            return try XCTUnwrap(payload[object] as? [String: Any])
        }
        try signIn(.claudeCode)
        let claude = try logins.login(.claudeCode, profile: nil)
        let loginHome = logins.profiles.loginHome(claude)
        try logins.prepare(.claudeCode, login: claude, workspace: workspace)
        let copy = workspace.appendingPathComponent(".noodle/home/.claude/.credentials.json")
        XCTAssertEqual(try fields(copy, "claudeAiOauth")["accessToken"] as? String, "token-default")
        XCTAssertEqual(try fields(copy, "claudeAiOauth")["refreshToken"] as? String, "")
        XCTAssertEqual(try fields(logins.profiles.accountHome(claude).appendingPathComponent(".credentials.json"), "claudeAiOauth")["refreshToken"] as? String, "r")
        var spent: String?
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: workspace, loginHome: loginHome) { login in
            spent = ((try? JSONSerialization.jsonObject(with: login) as? [String: Any])?["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String
            return Data(#"{"claudeAiOauth":{"accessToken":"renewed","refreshToken":"r2","expiresAt":4102444800000}}"#.utf8)
        })
        XCTAssertEqual(spent, "r", "The server renews with the refresh token the login keeps")
        try RestrictedHarnessStorage.exchange(provider: .claudeCode, workspace: workspace, loginHome: loginHome)
        XCTAssertEqual(try fields(copy, "claudeAiOauth")["accessToken"] as? String, "renewed")
        XCTAssertEqual(try fields(copy, "claudeAiOauth")["refreshToken"] as? String, "")

        try signIn(.codex)
        let codex = try logins.login(.codex, profile: nil)
        try logins.prepare(.codex, login: codex, workspace: workspace)
        XCTAssertEqual(try fields(workspace.appendingPathComponent(".noodle/home/.codex/auth.json"), "tokens") as? [String: String],
                       ["access_token": "a", "refresh_token": ""])
        XCTAssertEqual(try fields(logins.profiles.accountHome(codex).appendingPathComponent("auth.json"), "tokens") as? [String: String],
                       ["access_token": "a", "refresh_token": "r"])
        #endif
    }

    func testABotOnALoginNobodySignedInToSaysHowToSignIn() throws {
        XCTAssertThrowsError(try logins.prepare(.claudeCode, login: try logins.login(.claudeCode, profile: "Work"), workspace: workspace)) {
            XCTAssertEqual($0.localizedDescription,
                           "Not logged in: Nobody has signed in to Claude Code's Work profile on this server. Run: noodlectl harness login claude-code/Work")
        }
        XCTAssertThrowsError(try logins.prepare(.codex, login: try logins.login(.codex, profile: nil), workspace: workspace)) {
            XCTAssertEqual($0.localizedDescription, "Not logged in: Nobody has signed in to Codex on this server. Run: noodlectl harness login codex")
        }
    }

    /// A bot that cannot start for want of a login is paused for sign-in, as on the Mac, not reported as broken:
    /// the runtime knows the refusal by the words every host's says it with.
    func testAMissingLoginStopsABotAsOneWaitingForSignIn() throws {
        XCTAssertThrowsError(try logins.prepare(.codex, login: try logins.login(.codex, profile: nil), workspace: workspace)) {
            XCTAssertTrue(RestrictedHarnessStorage.isMissingLogin($0.localizedDescription), $0.localizedDescription)
            XCTAssertTrue(ClaudeProtocol.isAuthenticationFailure($0.localizedDescription), $0.localizedDescription)
        }
    }

    func testACheckListsTheLoginsNobodySignedInTo() throws {
        XCTAssertEqual(logins.unsigned(), [
            "Nobody has signed in to Claude Code on this server. Run: noodlectl harness login claude-code",
            "Nobody has signed in to Claude Code's Work profile on this server. Run: noodlectl harness login claude-code/Work",
            "Nobody has signed in to Codex on this server. Run: noodlectl harness login codex",
        ])
        try signIn(.claudeCode)
        try signIn(.claudeCode, profile: "Work")
        try signIn(.codex)
        XCTAssertEqual(logins.unsigned(), [])
    }

    /// The harness's own sign-in, kept to the login's folder so nothing lands in the server account's home.
    func testSigningInRunsTheHarnessesOwnSignInForThatLogin() throws {
        let work = try logins.login(.claudeCode, profile: "Work")
        let claude = try logins.signIn(.claudeCode, login: work)
        XCTAssertEqual(claude.arguments, ["auth", "login", "--claudeai"])
        #if os(Windows)
        XCTAssertEqual(claude.environment["HOME"], RestrictedTokenSandbox.native(logins.profiles.loginHome(work)))
        #else
        XCTAssertEqual(claude.environment["HOME"], logins.profiles.loginHome(work).path)
        #endif
        XCTAssertEqual(claude.environment["CLAUDE_CONFIG_DIR"], logins.profiles.accountHome(work).path)

        let own = try logins.login(.codex, profile: nil)
        let codex = try logins.signIn(.codex, login: own)
        XCTAssertEqual(codex.arguments, ["login", "--device-auth"])
        XCTAssertEqual(codex.environment["CODEX_HOME"], logins.profiles.accountHome(own).path)
        // Codex keeps the login in a file there, never in a keyring a server does not have.
        let settings = try String(contentsOf: logins.profiles.accountHome(own).appendingPathComponent("config.toml"), encoding: .utf8)
        XCTAssertTrue(settings.contains("cli_auth_credentials_store = \"file\""), settings)

        XCTAssertThrowsError(try logins.login(.claudeCode, profile: "Home")) {
            XCTAssertEqual($0.localizedDescription, "Claude Code has no profile called Home; add it under harnesses.claude-code.profiles first.")
        }
    }

    #if os(macOS)
    /// On a Mac, Claude Code signing in finds no `security` to put the login in the Keychain with, so it keeps it in
    /// the login's folder, where the server looks for it and copies it to bots, as on Linux.
    func testOnAMacASignInKeepsItsLoginInItsFolder() throws {
        let claude = try logins.signIn(.claudeCode, login: try logins.login(.claudeCode, profile: nil))
        let path = try XCTUnwrap(claude.environment["PATH"]).split(separator: ":").map(String.init)
        XCTAssertFalse(path.isEmpty)
        for folder in path {
            XCTAssertFalse(FileManager.default.isExecutableFile(atPath: folder + "/security"), folder)
        }
    }
    #endif
}
