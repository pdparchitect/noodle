// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ProductIdentity
import XCTest
@testable import NoodleCore

final class RestrictedHarnessStorageTests: XCTestCase {
    func testExpiredClaudeLoginCannotStartAfterFailedRenewal() throws {
        let (home, workspace, _) = try fixture()
        let expired = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":990000}}"#.utf8)
        let now = Date(timeIntervalSince1970: 1_000)
        func launchIssue() -> HarnessSetupError? {
            RestrictedHarnessStorage.launchIssue(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                  now: now, secret: { _, _ in expired })
        }
        XCTAssertTrue(RestrictedHarnessStorage.isMissingLogin(try XCTUnwrap(launchIssue()).localizedDescription))
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
            now: now, secret: { _, _ in expired })) { error in
            XCTAssertTrue(RestrictedHarnessStorage.isMissingLogin(error.localizedDescription))
        }
        let renewed = Data(#"{"claudeAiOauth":{"accessToken":"replacement","refreshToken":"next","expiresAt":1120000}}"#.utf8)
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                               secret: { _, _ in expired }, refresh: { _ in renewed }))
        XCTAssertNil(launchIssue(), "The host's renewal supersedes the expired source")
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
                                             now: now, secret: { _, _ in expired })
    }

    func testClaudePreparationLogsTheSelectedProfileAndPreparedFileOnEveryStart() throws {
        let (home, workspace, _) = try fixture()
        let profile = UUID(), bot = HarnessLoginLog.bot(workspace)
        let now = Date(timeIntervalSince1970: 1_000)
        let source = Data(#"{"claudeAiOauth":{"accessToken":"private-access","expiresAt":1010000,"refreshToken":"private-refresh"}}"#.utf8)
        let lock = NSLock()
        nonisolated(unsafe) var lines: [String] = []
        let previous = ProductLog.sink
        defer { ProductLog.sink = previous }
        ProductLog.sink = { entry in
            guard entry.line.hasPrefix("login-prepared bot=" + bot + " ") else { return }
            XCTAssertEqual(entry.line, entry.shown)
            lock.withLock { lines.append(entry.line) }
        }
        func prepare() throws {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                 profileID: profile, now: now, secret: { _, _ in source })
        }
        func expectedLine(seconds: Int) throws -> String {
            let file = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude").read(".credentials.json", limit: 4096)
            let fingerprint = HarnessLoginLog.fingerprint(file)
            return "login-prepared bot=\(bot) harness=claude-code profile=\(profile.uuidString) expected=\(fingerprint) file=\(fingerprint) expected-expires-in=\(seconds)s file-expires-in=\(seconds)s"
        }
        try prepare()
        let initial = try expectedLine(seconds: 10)
        try prepare() // A restart with exactly the same login still needs its own record.
        let fresh = Data(#"{"claudeAiOauth":{"accessToken":"renewed-private","expiresAt":1120000,"refreshToken":"renewed-refresh"}}"#.utf8)
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                               secret: { _, _ in source }, refresh: { _ in fresh }))
        try prepare() // The source item still has the old credentials; the bot gets Noodle's renewal.
        let renewed = try expectedLine(seconds: 120)
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: workspace, now: now)
        XCTAssertThrowsError(try prepare())
        XCTAssertEqual(lock.withLock { lines }, [initial, initial, renewed])
    }

    func testClaudePreparationReportsWhenTheFileChangedAfterHandoff() throws {
        let (home, workspace, _) = try fixture()
        let expected = Data(#"{"claudeAiOauth":{"accessToken":"intended","expiresAt":1200000}}"#.utf8)
        let changed = Data(#"{"claudeAiOauth":{"accessToken":"replaced","expiresAt":900000}}"#.utf8)
        let bot = HarnessLoginLog.bot(workspace)
        let folder = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude", create: true)
        let recorded = expectation(description: "Prepared login read back from the workspace")
        let previous = ProductLog.sink
        defer { ProductLog.sink = previous }
        ProductLog.sink = { entry in
            if entry.line.hasPrefix("login-handed bot=" + bot + " ") {
                do { try folder.writeData(changed, named: ".credentials.json") }
                catch { XCTFail("Replacing the fixture login failed: " + error.localizedDescription) }
            }
            if entry.line.hasPrefix("login-prepared bot=" + bot + " ") {
                XCTAssertTrue(entry.shown.hasSuffix("expected=\(HarnessLoginLog.fingerprint(expected)) file=\(HarnessLoginLog.fingerprint(changed)) expected-expires-in=200s file-expires-in=-100s"))
                recorded.fulfill()
            }
        }
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
            now: Date(timeIntervalSince1970: 1_000), secret: { _, _ in expected }))
        wait(for: [recorded], timeout: 1)
    }

    func testClaudeExpiryOutsideTheIntegerRangeHasNoDiagnosticCountdown() throws {
        let beyondRange = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":1e30}}"#.utf8)
        XCTAssertNil(ClaudeLoginRefresh.expiresIn(beyondRange))
        let (home, workspace, _) = try fixture()
        let now = Date(timeIntervalSince1970: 1_000)
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
                                             now: now, secret: { _, _ in beyondRange })
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: workspace, now: now)
        XCTAssertEqual(RestrictedHarnessStorage.refusedUntil(provider: .claudeCode, workspace: workspace), now + 300)
    }

    func testClaudeCopiesOnlyOAuthFromItsExactKeychainItemWithoutTheRefreshToken() throws {
        let (home, first, second) = try fixture()
        // A Keychain login does not need a shared config directory to exist.
        var login = Data(#"{"claudeAiOauth":{"accessToken":"first","refreshToken":"refresh","expiresAt":9999999999999},"mcpOAuth":{"unrelated":"secret"}}"#.utf8)
        var lookups = 0
        func prepare(_ workspace: URL) throws {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home) { service, account in
                XCTAssertEqual(service, "Claude Code-credentials")
                XCTAssertEqual(account, NSUserName())
                lookups += 1
                return login
            }
        }
        try prepare(first); try prepare(second)
        let a = try WorkspaceMailbox(workspace: first, path: ".noodle/home/.claude")
        let b = try WorkspaceMailbox(workspace: second, path: ".noodle/home/.claude")
        let seeded = try a.read(".credentials.json", limit: 4096)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: seeded) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["claudeAiOauth"])
        let oauth = try claudeOAuth(seeded)
        XCTAssertEqual(oauth["accessToken"] as? String, "first")
        XCTAssertEqual((oauth["expiresAt"] as? NSNumber)?.int64Value, 9_999_999_999_999)
        // The refresh token stays with Noodle, so a copy taken from the bot works only until its access token expires.
        XCTAssertEqual(oauth["refreshToken"] as? String, "")
        XCTAssertFalse(String(decoding: seeded, as: UTF8.self).contains(#""refresh""#))
        XCTAssertEqual(try b.read(".credentials.json", limit: 4096), seeded)
        let attributes = try FileManager.default.attributesOfItem(atPath: RestrictedHarnessStorage.home(workspace: first).appendingPathComponent(".claude/.credentials.json").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        // Noodle still renews with the refresh token it keeps.
        var kept: String?
        XCTAssertFalse(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: first, loginHome: home, secret: { _, _ in login }) {
            kept = try self.claudeOAuth($0)["refreshToken"] as? String
            return nil
        })
        XCTAssertEqual(kept, "refresh")
        login = Data(#"{"claudeAiOauth":{"accessToken":"new-sign-in"}}"#.utf8)
        try prepare(first)
        XCTAssertTrue(String(decoding: try a.read(".credentials.json", limit: 4096), as: UTF8.self).contains("new-sign-in"))
        XCTAssertEqual(lookups, 3)
    }

    private func claudeOAuth(_ data: Data) throws -> [String: Any] {
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(payload["claudeAiOauth"] as? [String: Any])
    }

    func testClaudeFileFallbackImportsNoSettingsHooksOrHistory() throws {
        let (home, workspace, _) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".claude", create: true)
        try source.writeData(Data(#"{"claudeAiOauth":{"accessToken":"file-login"}}"#.utf8), named: ".credentials.json")
        for name in ["settings.json", "history.jsonl", "CLAUDE.md"] {
            try source.writeData(Data("private account context".utf8), named: name)
        }
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, secret: { _, _ in nil })
        let destination = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude")
        XCTAssertTrue(destination.contains(".credentials.json"))
        for name in ["settings.json", "history.jsonl", "CLAUDE.md"] { XCTAssertFalse(destination.contains(name)) }
    }

    func testClaudeMissingMalformedAndDeniedLoginsFailClosed() throws {
        for login in [nil, Data("invalid".utf8), Data(#"{"claudeAiOauth":{"accessToken":""}}"#.utf8)] as [Data?] {
            let (home, workspace, _) = try fixture()
            XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
                secret: { _, _ in login }))
        }
        let (home, workspace, _) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".claude", create: true)
        try source.writeData(Data(#"{"claudeAiOauth":{"accessToken":"stale-file"}}"#.utf8), named: ".credentials.json")
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
            secret: { _, _ in throw HarnessSetupError("Keychain denied") }))
        let destination = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude")
        XCTAssertFalse(destination.contains(".credentials.json"))
    }

    /// A bot that was never signed in pauses for sign-in and comes back by itself once it is,
    /// instead of restarting over and over.
    func testAMissingLoginReadsAsASignInFailure() throws {
        for provider in [HarnessProvider.claudeCode, .antigravity] {
            let (home, workspace, _) = try fixture()
            // As a default profile's folders are laid out, before anyone signs in.
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
            XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: provider, workspace: workspace, loginHome: home,
                secret: { _, _ in nil })) {
                let text = $0.localizedDescription
                XCTAssertTrue(provider == .claudeCode ? ClaudeProtocol.isAuthenticationFailure(text)
                              : AntigravityProtocol.isAuthenticationFailure(text), text)
            }
        }
    }

    func testClaudeLoginIsReadThroughTheSecurityToolThatOwnsTheItem() throws {
        // Claude Code writes the item with /usr/bin/security, so only that tool
        // stays trusted across token refreshes. A direct read prompts every time.
        var calls: [[String]] = []
        func read(_ status: Int32, _ output: String) throws -> Data? {
            try RestrictedHarnessStorage.readSecret(service: "Claude Code-credentials", account: "someone") { arguments in
                calls.append(arguments)
                return (status, Data(output.utf8))
            }
        }
        XCTAssertEqual(try read(0, "{\"claudeAiOauth\":{}}\n"), Data(#"{"claudeAiOauth":{}}"#.utf8))
        XCTAssertEqual(calls, [["find-generic-password", "-s", "Claude Code-credentials", "-a", "someone", "-w"]])
        // The tool prints hex when the stored bytes are not plain text.
        XCTAssertEqual(try read(0, "7b22c3a9227d\n"), Data(#"{"é"}"#.utf8))
        XCTAssertNil(try read(44, ""))
        XCTAssertThrowsError(try read(36, ""))
        XCTAssertThrowsError(try read(0, ""))
    }

    func testFXLoginIsReadThroughTheSecurityToolThatOwnsTheItem() throws {
        // FX recreates its items on token refresh, which drops any Always Allow
        // given to the host. The security tool stays trusted.
        for service in ["FX_OAUTH_SESSION_V1", "FX_AI_GATEWAY_API_KEY"] {
            var calls: [[String]] = []
            let data = try RestrictedHarnessStorage.readSecret(service: service, account: "someone") { arguments in
                calls.append(arguments)
                return (0, Data("{\"session\":1}\n".utf8))
            }
            XCTAssertEqual(data, Data(#"{"session":1}"#.utf8))
            XCTAssertEqual(calls, [["find-generic-password", "-s", service, "-a", "someone", "-w"]])
        }
    }

    func testClaudeRedirectedCredentialDestinationIsRejectedBeforeLookup() throws {
        let (home, workspace, other) = try fixture()
        let privateHome = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home", create: true)
        try privateHome.symlink(".claude", destination: other.path)
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
            secret: { _, _ in XCTFail("Must reject redirection before reading login"); return nil }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent(".credentials.json").path))
    }

    private func fixture() throws -> (URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repo = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let first = try repo.createAgent(named: "First"), second = try repo.createAgent(named: "Second")
        return (root.appendingPathComponent("Home"), repo.directory(for: first.agent), repo.directory(for: second.agent))
    }

    func testGrokCopiesOnlyLoginAndHandsARefreshBackToEveryBot() throws {
        for provider in [HarnessProvider.grokBuild] {
            let (home, first, second) = try fixture()
            let path = ".grok"
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let source = try WorkspaceMailbox(workspace: home, path: path, create: true)
            try source.writeData(Data("login-one".utf8), named: "auth.json")
            try source.writeData(Data("private history".utf8), named: "sessions.json")
            try source.writeData(Data("private hooks".utf8), named: "config.toml")
            for workspace in [first, second] {
                try RestrictedHarnessStorage.prepare(provider: provider, workspace: workspace, loginHome: home,
                    secret: { _, _ in XCTFail("No Keychain lookup needed"); return nil })
            }
            let a = try WorkspaceMailbox(workspace: first, path: ".noodle/home/" + path)
            let b = try WorkspaceMailbox(workspace: second, path: ".noodle/home/" + path)
            XCTAssertFalse(a.contains("sessions.json"))
            // A refresh spends the refresh token every copy holds. The new login
            // must reach the source and the other bot, or they are left signed out.
            try a.writeData(Data("refreshed".utf8), named: "auth.json")
            try RestrictedHarnessStorage.prepare(provider: provider, workspace: first, loginHome: home, secret: { _, _ in nil })
            XCTAssertEqual(try a.read("auth.json", limit: 100), Data("refreshed".utf8))
            XCTAssertEqual(try source.read("auth.json", limit: 100), Data("refreshed".utf8))
            try RestrictedHarnessStorage.prepare(provider: provider, workspace: second, loginHome: home, secret: { _, _ in nil })
            XCTAssertEqual(try b.read("auth.json", limit: 100), Data("refreshed".utf8))
            try source.writeData(Data("new-sign-in".utf8), named: "auth.json")
            try RestrictedHarnessStorage.prepare(provider: provider, workspace: first, loginHome: home, secret: { _, _ in nil })
            XCTAssertEqual(try a.read("auth.json", limit: 100), Data("new-sign-in".utf8))
        }
    }

    /// Codex's copy keeps the access token but not the refresh token, which stays in the login's own
    /// file for Noodle to renew with. A renewal there reaches every bot; nothing a bot writes goes back.
    func testCodexCopiesOnlyTheLoginAndNotItsRefreshToken() throws {
        let (home, first, second) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".codex", create: true)
        let login = Data(#"{"auth_mode":"chatgpt","last_refresh":"2026-11-20T10:00:00Z","tokens":{"access_token":"access-one","account_id":"account","id_token":"id-one","refresh_token":"refresh-one"}}"#.utf8)
        try source.writeData(login, named: "auth.json")
        try source.writeData(Data("private history".utf8), named: "sessions.json")
        try source.writeData(Data("private hooks".utf8), named: "config.toml")
        for workspace in [first, second] {
            try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: home,
                secret: { _, _ in XCTFail("No Keychain lookup needed"); return nil })
        }
        let a = try WorkspaceMailbox(workspace: first, path: ".noodle/home/.codex")
        let b = try WorkspaceMailbox(workspace: second, path: ".noodle/home/.codex")
        XCTAssertFalse(a.contains("sessions.json"))
        XCTAssertFalse(try String(decoding: a.read("config.toml", limit: 100), as: UTF8.self).contains("private hooks"))
        func auth(_ copy: WorkspaceMailbox) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: copy.read("auth.json", limit: 4096)) as? [String: Any])
        }
        for copy in [a, b] {
            XCTAssertEqual(try auth(copy)["tokens"] as? [String: String],
                           ["access_token": "access-one", "account_id": "account", "id_token": "id-one", "refresh_token": ""])
            XCTAssertEqual(try auth(copy)["last_refresh"] as? String, "2026-11-20T10:00:00Z")
            XCTAssertEqual(try auth(copy)["auth_mode"] as? String, "chatgpt")
        }
        XCTAssertEqual(try source.read("auth.json", limit: 4096), login, "The login itself keeps its refresh token")
        // A bot cannot renew the login, so nothing it writes reaches the login or the other bot.
        try a.writeData(Data(#"{"tokens":{"access_token":"planted","refresh_token":"planted"}}"#.utf8), named: "auth.json")
        for workspace in [first, second] { try RestrictedHarnessStorage.exchange(provider: .codex, workspace: workspace, loginHome: home) }
        XCTAssertEqual(try source.read("auth.json", limit: 4096), login)
        XCTAssertEqual((try auth(a)["tokens"] as? [String: String])?["access_token"], "access-one")
        // Noodle renews the login in its own file, and every running bot gets the new access token without the refresh token.
        try source.writeData(Data(#"{"auth_mode":"chatgpt","last_refresh":"2026-11-28T10:00:00Z","tokens":{"access_token":"access-two","refresh_token":"refresh-two"}}"#.utf8), named: "auth.json")
        for workspace in [first, second] { try RestrictedHarnessStorage.exchange(provider: .codex, workspace: workspace, loginHome: home) }
        for copy in [a, b] {
            XCTAssertEqual(try auth(copy)["tokens"] as? [String: String], ["access_token": "access-two", "refresh_token": ""])
        }
    }

    /// Custom models route through the provider the person chose, so a restricted
    /// bot gets that choice and its catalogue, but no commands, servers or hooks.
    /// A bot on the app's default Codex login keeps the person's model routing, which is not a login.
    func testCodexRoutingCanComeFromAnotherHomeThanTheLogin() throws {
        let (root, workspace, _) = try fixture()
        let login = root.appendingPathComponent("default"), settings = root.appendingPathComponent("person")
        for home in [login, settings] { try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true) }
        try WorkspaceMailbox(workspace: login, path: ".codex", create: true).writeData(Data("app-login".utf8), named: "auth.json")
        let person = try WorkspaceMailbox(workspace: settings, path: ".codex", create: true)
        try person.writeData(Data("person-login".utf8), named: "auth.json")
        try person.writeData(Data("model_provider = \"opencodex\"\n".utf8), named: "config.toml")
        try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: login, settingsHome: settings)
        let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.codex")
        XCTAssertEqual(try copy.read("auth.json", limit: 100), Data("app-login".utf8))
        XCTAssertTrue(String(decoding: try copy.read("config.toml", limit: 4096), as: UTF8.self).contains("model_provider = \"opencodex\""))
    }

    func testCodexCarriesOnlyModelRoutingIntoTheBotsConfig() throws {
        let (home, workspace, _) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".codex", create: true)
        try source.writeData(Data("login".utf8), named: "auth.json")
        let catalogue = home.appendingPathComponent("catalogue.json")
        try Data(#"{"models":[{"slug":"ollama-cloud/deepseek"}]}"#.utf8).write(to: catalogue)
        try source.writeData(Data("""
            model = "gpt-5"
            model_provider = "opencodex"
            model_catalog_json = "\(catalogue.path)"
            notify = ["/bin/sh", "-c", "private notify"]

            [mcp_servers.private]
            command = "private-server"

            [model_providers.opencodex]
            name = "OpenCodeX"
            base_url = "http://127.0.0.1:10100/v1"
            wire_api = "responses"

            [model_providers.opencodex.http_headers]
            X-Route = "ollama"

            [model_providers.opencodex.auth]
            command = "private-token-command"

            [projects."/private/project"]
            trust_level = "trusted"
            """.utf8), named: "config.toml")
        try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: home)
        let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.codex")
        let config = String(decoding: try copy.read("config.toml", limit: 10_000), as: UTF8.self)
        XCTAssertEqual(config, """
            cli_auth_credentials_store = "file"
            model_provider = "opencodex"
            model_catalog_json = "\(copy.url.appendingPathComponent("model-catalog.json").path)"

            [model_providers.opencodex]
            name = "OpenCodeX"
            base_url = "http://127.0.0.1:10100/v1"
            wire_api = "responses"

            [model_providers.opencodex.http_headers]
            X-Route = "ollama"

            """)
        XCTAssertEqual(try copy.read("model-catalog.json", limit: 1000), try Data(contentsOf: catalogue))
    }

    func testANewSignInWinsOverARefreshMadeFromTheOldLogin() throws {
        let (home, workspace, _) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".codex", create: true)
        try source.writeData(Data("old-login".utf8), named: "auth.json")
        try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: home)
        let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.codex")
        try copy.writeData(Data("old-login-refreshed".utf8), named: "auth.json")
        try source.writeData(Data("new-sign-in".utf8), named: "auth.json")
        try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: home)
        XCTAssertEqual(try copy.read("auth.json", limit: 100), Data("new-sign-in".utf8))
        XCTAssertEqual(try source.read("auth.json", limit: 100), Data("new-sign-in".utf8))
    }

    func testARunningBotsRefreshReachesTheOtherRunningBotsWithoutARestart() throws {
        let (home, first, second) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".grok", create: true)
        try source.writeData(Data("login-one".utf8), named: "auth.json")
        for workspace in [first, second] { try RestrictedHarnessStorage.prepare(provider: .grokBuild, workspace: workspace, loginHome: home) }
        let a = try WorkspaceMailbox(workspace: first, path: ".noodle/home/.grok")
        let b = try WorkspaceMailbox(workspace: second, path: ".noodle/home/.grok")
        try a.writeData(Data("refreshed".utf8), named: "auth.json")
        for workspace in [first, second] { try RestrictedHarnessStorage.exchange(provider: .grokBuild, workspace: workspace, loginHome: home) }
        XCTAssertEqual(try b.read("auth.json", limit: 100), Data("refreshed".utf8))
        XCTAssertEqual(try source.read("auth.json", limit: 100), Data("refreshed".utf8))
        // A bot on another login is left alone.
        let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        try RestrictedHarnessStorage.exchange(provider: .grokBuild, workspace: second, loginHome: other)
        XCTAssertEqual(try b.read("auth.json", limit: 100), Data("refreshed".utf8))
    }

    /// A bot holds no refresh token, so whatever it writes to its copy stays with it: the
    /// other bots and its own next start get the shared login, never the bot's.
    func testWhatABotWritesToItsClaudeLoginNeverReachesTheOthers() throws {
        let (home, first, second) = try fixture()
        var login = Data(#"{"claudeAiOauth":{"accessToken":"first","refreshToken":"one"}}"#.utf8)
        func prepare(_ workspace: URL) throws {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home) { _, _ in login } != nil
        }
        try prepare(first); try prepare(second)
        let a = try WorkspaceMailbox(workspace: first, path: ".noodle/home/.claude")
        let b = try WorkspaceMailbox(workspace: second, path: ".noodle/home/.claude")
        let handed = try b.read(".credentials.json", limit: 4096)
        try a.writeData(Data(#"{"claudeAiOauth":{"accessToken":"planted","refreshToken":"two"}}"#.utf8), named: ".credentials.json")
        try prepare(first); try prepare(second)
        XCTAssertEqual(try b.read(".credentials.json", limit: 4096), handed)
        XCTAssertEqual(try a.read(".credentials.json", limit: 4096), handed)
        // Signing in again changes the item, and that login replaces every copy.
        login = Data(#"{"claudeAiOauth":{"accessToken":"new-sign-in"}}"#.utf8)
        try prepare(second)
        XCTAssertTrue(String(decoding: try b.read(".credentials.json", limit: 4096), as: UTF8.self).contains("new-sign-in"))
    }

    func testALoginThatFailedIsNotStartedAgainUntilItChanges() throws {
        let (home, first, second) = try fixture()
        var login = Data(#"{"claudeAiOauth":{"accessToken":"first","refreshToken":"spent"}}"#.utf8)
        func prepare(_ workspace: URL) throws {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home) { _, _ in login }
        }
        // Asked before the start, without changing any copy.
        func refused() -> Bool {
            RestrictedHarnessStorage.launchIssue(provider: .claudeCode, workspace: first, loginHome: home) { _, _ in login } != nil
        }
        try prepare(first); try prepare(second)
        XCTAssertFalse(refused())
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first)
        XCTAssertTrue(refused())
        XCTAssertThrowsError(try prepare(first)) {
            XCTAssertTrue(ClaudeProtocol.isAuthenticationFailure($0.localizedDescription), "\($0.localizedDescription)")
        }
        // A renewal is a different login, so it gets a start.
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: second, loginHome: home,
                                                                secret: { _, _ in login }) { _ in
            Data(#"{"claudeAiOauth":{"accessToken":"renewed","refreshToken":"two"}}"#.utf8)
        })
        XCTAssertFalse(refused())
        try prepare(first)
        // And so does a new sign-in, once the refreshed login failed too.
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first)
        XCTAssertThrowsError(try prepare(first))
        XCTAssertTrue(refused())
        login = Data(#"{"claudeAiOauth":{"accessToken":"new-sign-in","refreshToken":"three"}}"#.utf8)
        XCTAssertFalse(refused())
        try prepare(first)
        try prepare(first)
    }

    /// A refusal can be the vendor's passing trouble, so the same login is started again after a
    /// while: five minutes, twice as long after each further refusal, never more than four hours.
    func testARefusedLoginIsStartedAgainAfterAWhileThatGrowsWithEachRefusal() throws {
        let (home, first, _) = try fixture()
        let login = Data(#"{"claudeAiOauth":{"accessToken":"first","refreshToken":"spent"}}"#.utf8)
        let failure = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minutes: Double) -> Date { failure.addingTimeInterval(minutes * 60) }
        func refused(_ minutes: Double) -> Bool {
            RestrictedHarnessStorage.launchIssue(provider: .claudeCode, workspace: first, loginHome: home, now: at(minutes)) { _, _ in login } != nil
        }
        func prepare(_ minutes: Double) throws {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: first, loginHome: home, now: at(minutes)) { _, _ in login }
        }
        try prepare(0)
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first, now: at(0))
        XCTAssertEqual(RestrictedHarnessStorage.refusedUntil(provider: .claudeCode, workspace: first), at(5))
        XCTAssertTrue(refused(4.9))
        XCTAssertThrowsError(try prepare(4.9))
        XCTAssertFalse(refused(5))
        try prepare(5)
        // Refused again on the same login: twice as long.
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first, now: at(5))
        XCTAssertTrue(refused(14.9))
        XCTAssertFalse(refused(15))
        try prepare(15)
        for _ in 0..<10 { try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first, now: at(15)) }
        XCTAssertTrue(refused(15 + 4 * 60 - 0.1))
        XCTAssertFalse(refused(15 + 4 * 60))
        // Retry Now forgets the refusal at once.
        RestrictedHarnessStorage.forgetRefusedLogin(provider: .claudeCode, workspace: first)
        XCTAssertNil(RestrictedHarnessStorage.refusedUntil(provider: .claudeCode, workspace: first))
        XCTAssertFalse(refused(16))
        try prepare(16)
        // And a refusal after that starts again from five minutes.
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first, now: at(16))
        XCTAssertTrue(refused(20.9))
        XCTAssertFalse(refused(21))
    }

    /// The refusal lapses at expiry, but a failed renewal must still stop the launch.
    func testARefusedLoginNeedsRenewalOnceItsAccessTokenExpires() throws {
        let (home, first, _) = try fixture()
        let failure = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = Int64(failure.addingTimeInterval(2 * 60).timeIntervalSince1970 * 1000)
        let login = Data(#"{"claudeAiOauth":{"accessToken":"first","refreshToken":"spent","expiresAt":\#(expiry)}}"#.utf8)
        func issue(_ minutes: Double) -> HarnessSetupError? {
            RestrictedHarnessStorage.launchIssue(provider: .claudeCode, workspace: first, loginHome: home,
                                                  now: failure.addingTimeInterval(minutes * 60)) { _, _ in login }
        }
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: first, loginHome: home, now: failure) { _, _ in login }
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first, now: failure)
        XCTAssertTrue(RestrictedHarnessStorage.isRefusal(try XCTUnwrap(issue(1.9)).localizedDescription))
        XCTAssertTrue(RestrictedHarnessStorage.isMissingLogin(try XCTUnwrap(issue(2)).localizedDescription))
    }

    /// The host checks a bot on a profile against the profile's own login item, never the person's.
    func testABotOnAProfileIsRefusedUntilItsProfileSignsInAgain() throws {
        let (home, first, _) = try fixture()
        let profiles = HarnessProfileStore(root: home.deletingLastPathComponent().appendingPathComponent("Profiles"))
        let profile = try profiles.create(provider: .claudeCode, named: "Work")
        var person = Data(#"{"claudeAiOauth":{"accessToken":"person","refreshToken":"one"}}"#.utf8)
        var work = Data(#"{"claudeAiOauth":{"accessToken":"work","refreshToken":"spent"}}"#.utf8)
        var items: [String] = []
        let secret = profiles.loginSecret(profile) { service, _ in
            items.append(service)
            return service == "Claude Code-credentials" ? person : work
        }
        let loginHome = profiles.loginHome(profile)
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: first, loginHome: loginHome, secret: secret)
        XCTAssertTrue(items.allSatisfy { $0.hasPrefix("Claude Code-credentials-") }, "\(items)")
        let copy = try WorkspaceMailbox(workspace: first, path: ".noodle/home/.claude").read(".credentials.json", limit: 4096)
        XCTAssertTrue(String(decoding: copy, as: UTF8.self).contains("work"))
        try RestrictedHarnessStorage.loginFailed(provider: .claudeCode, workspace: first)
        func refused() -> Bool {
            RestrictedHarnessStorage.launchIssue(provider: .claudeCode, workspace: first, loginHome: loginHome, secret: secret) != nil
        }
        XCTAssertTrue(refused())
        person = Data(#"{"claudeAiOauth":{"accessToken":"person-again","refreshToken":"two"}}"#.utf8)
        XCTAssertTrue(refused(), "The person's own sign-in is not the profile's")
        work = Data(#"{"claudeAiOauth":{"accessToken":"work-again","refreshToken":"three"}}"#.utf8)
        XCTAssertFalse(refused())
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: first, loginHome: loginHome, secret: secret)
        XCTAssertNil(RestrictedHarnessStorage.refusedUntil(provider: .claudeCode, workspace: first))
    }

    /// A bot keeps no copy of a login it no longer uses, such as the one the harness's CLI keeps,
    /// even when there is no new login yet to replace it.
    func testACopyOfAnotherLoginIsDroppedEvenWithNoLoginToReplaceIt() throws {
        let (root, workspace, _) = try fixture()
        let cli = root.appendingPathComponent("cli"), own = root.appendingPathComponent("own")
        try WorkspaceMailbox(workspace: try made(cli), path: ".codex", create: true).writeData(Data("cli-login".utf8), named: "auth.json")
        _ = try WorkspaceMailbox(workspace: try made(own), path: ".codex", create: true)
        try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: cli)
        let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.codex")
        XCTAssertTrue(copy.contains("auth.json"))
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: own))
        XCTAssertFalse(copy.contains("auth.json"))
    }

    private func made(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testAClaudeLoginIsDueHalfAnHourBeforeItExpires() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func login(expiresIn seconds: TimeInterval) -> Data {
            Data(#"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":\#(Int((now.timeIntervalSince1970 + seconds) * 1000))}}"#.utf8)
        }
        XCTAssertTrue(ClaudeLoginRefresh.isDue(login(expiresIn: 29 * 60), now: now))
        XCTAssertFalse(ClaudeLoginRefresh.isDue(login(expiresIn: 31 * 60), now: now))
        XCTAssertFalse(ClaudeLoginRefresh.isDue(Data(#"{"claudeAiOauth":{"accessToken":"a"}}"#.utf8), now: now), "Nothing to renew with")
    }

    func testHealthyClaudeProfileCanStartWhileAnotherProfilesRenewalIsBlocked() throws {
        let (home, first, second) = try fixture()
        let profiles = HarnessProfileStore(root: home.deletingLastPathComponent().appendingPathComponent("Noodle"))
        let slow = try profiles.create(provider: .claudeCode, named: "Slow")
        let ready = try profiles.create(provider: .claudeCode, named: "Ready")
        let slowHome = profiles.loginHome(slow), readyHome = profiles.loginHome(ready)
        let login = Data(#"{"claudeAiOauth":{"accessToken":"ready","expiresAt":4102444800000}}"#.utf8)
        let logins = SharedLogins()
        let entered = expectation(description: "First profile is reading its credentials")
        let release = DispatchSemaphore(value: 0)
        let finished = expectation(description: "First profile finished")
        DispatchQueue.global().async {
            logins.refreshClaudeIfDue(workspace: first, loginHome: slowHome, executable: home) { _, _ in
                entered.fulfill()
                release.wait()
                return nil
            }
            finished.fulfill()
        }
        wait(for: [entered], timeout: 5)
        let started = expectation(description: "Second profile passed its renewal check independently")
        DispatchQueue.global().async {
            logins.refreshClaudeIfDue(workspace: second, loginHome: readyHome, executable: home) { _, _ in login }
            started.fulfill()
        }
        let outcome = XCTWaiter.wait(for: [started], timeout: 5)
        release.signal()
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(outcome, .completed)
    }

    func testRunningBotReceivesChangedCredentialsWhileAnotherProfileIsBlocked() throws {
        let (home, first, second) = try fixture()
        let profiles = HarnessProfileStore(root: home.deletingLastPathComponent().appendingPathComponent("Noodle"))
        let slow = try profiles.create(provider: .claudeCode, named: "Slow")
        let ready = try profiles.create(provider: .claudeCode, named: "Ready")
        let slowHome = profiles.loginHome(slow), readyHome = profiles.loginHome(ready)
        let old = Data(#"{"claudeAiOauth":{"accessToken":"old","expiresAt":4102444800000}}"#.utf8)
        let new = Data(#"{"claudeAiOauth":{"accessToken":"new","expiresAt":4102444800000}}"#.utf8)
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: first, loginHome: slowHome) { _, _ in old }
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: second, loginHome: readyHome) { _, _ in old }
        let logins = SharedLogins(updateInterval: .milliseconds(20))
        let slowOwner = NSObject(), readyOwner = NSObject()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchGroup()
        release.enter()
        defer {
            logins.remove(slowOwner)
            logins.remove(readyOwner)
            release.leave()
        }
        let account = try WorkspaceMailbox(workspace: second, path: ".noodle/home/.claude")
        let changed = expectation(description: "Running bot received its profile's new sign-in")
        changed.assertForOverFulfill = false
        let changes = try account.observeChanges(on: .global()) {
            if let data = try? account.read(".credentials.json", limit: 4096), data == new { changed.fulfill() }
        }
        defer { changes.cancel() }
        let readyItem = home.deletingLastPathComponent().appendingPathComponent("ready-login")
        try old.write(to: readyItem, options: .atomic)
        let readyRead = DispatchSemaphore(value: 0)
        logins.add(readyOwner, provider: .claudeCode, workspace: second, loginHome: readyHome,
                   secret: { _, _ in
                       let item = try Data(contentsOf: readyItem)
                       readyRead.signal()
                       return item
                   }, writeSecret: nil, restricted: true, executable: home, environment: [:])
        XCTAssertEqual(readyRead.wait(timeout: .now() + 5), .success)
        logins.add(slowOwner, provider: .claudeCode, workspace: first, loginHome: slowHome,
                   secret: { _, _ in entered.signal(); release.wait(); return old }, writeSecret: nil,
                   restricted: true, executable: home, environment: [:])
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        try new.write(to: readyItem, options: .atomic)
        wait(for: [changed], timeout: 5)
        XCTAssertEqual(try claudeOAuth(account.read(".credentials.json", limit: 4096))["accessToken"] as? String, "new")
    }

    func testConcurrentStartsOnOneClaudeProfileSpendTheRefreshTokenOnce() throws {
        let (home, first, second) = try fixture()
        let root = home.deletingLastPathComponent()
        let (executable, attempts) = (root.appendingPathComponent("claude"), root.appendingPathComponent("attempts"))
        try Data("""
        #!/bin/sh
        echo attempt >> "${0%/*}/attempts"
        printf '%s' '{"claudeAiOauth":{"accessToken":"renewed","refreshToken":"next","expiresAt":4102444800000}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        exec /bin/sleep 30
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let login = Data(#"{"claudeAiOauth":{"accessToken":"expired","refreshToken":"once","expiresAt":1}}"#.utf8)
        let logins = SharedLogins()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            logins.refreshClaudeIfDue(workspace: index == 0 ? first : second, loginHome: home, executable: executable) { _, _ in login }
        }
        XCTAssertEqual(try String(contentsOf: attempts, encoding: .utf8), "attempt\n")
        for workspace in [first, second] {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home) { _, _ in login }
            let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude").read(".credentials.json", limit: 4096)
            XCTAssertEqual(try claudeOAuth(copy)["accessToken"] as? String, "renewed")
        }
    }

    func testPeriodicRenewalPreservesASignInMadeWhileClaudeWasRunning() throws {
        let (home, first, second) = try fixture()
        let root = home.deletingLastPathComponent()
        let item = root.appendingPathComponent("fixture-item")
        let executable = root.appendingPathComponent("claude")
        let original = #"{"claudeAiOauth":{"accessToken":"original","refreshToken":"one","expiresAt":1120000}}"#
        let newSignIn = #"{"claudeAiOauth":{"accessToken":"signed-in","refreshToken":"two","expiresAt":4102444800000}}"#
        let lateRenewal = #"{"claudeAiOauth":{"accessToken":"late","refreshToken":"three","expiresAt":4102444800000}}"#
        try Data(original.utf8).write(to: item)
        // The fake Keychain changes after renewal starts, before the CLI hands back its result.
        try Data("""
        #!/bin/sh
        printf '%s' '\(newSignIn)' > "${0%/*}/fixture-item"
        printf '%s' '\(lateRenewal)' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        exec /bin/sleep 30
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let read: (String, String) throws -> Data? = { _, _ in try Data(contentsOf: item) }
        var writes = 0
        let write: (String, String, Data) throws -> Void = { _, _, data in writes += 1; try data.write(to: item) }
        let bots = try [first, second].map { workspace in
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                  now: Date(timeIntervalSince1970: 1_000), secret: read)
            return SharedLogins.Bot(provider: .claudeCode, workspace: workspace, loginHome: home, secret: read,
                                    writeSecret: write, restricted: true, executable: executable, environment: [:])
        }
        SharedLogins().keepCurrent(bots)
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(try Data(contentsOf: item), Data(newSignIn.utf8))
        for workspace in [first, second] {
            let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude").read(".credentials.json", limit: 4096)
            XCTAssertEqual(try claudeOAuth(copy)["accessToken"] as? String, "signed-in")
        }
    }

    func testFailedClaudeRenewalOnlyDelaysTheLoginThatFailed() throws {
        let (home, workspace, _) = try fixture()
        let root = home.deletingLastPathComponent()
        let executable = root.appendingPathComponent("claude")
        let attempts = root.appendingPathComponent("attempts")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".claude", create: true)
        let name = ".credentials.json"
        let expired = #"{"claudeAiOauth":{"accessToken":"old","refreshToken":"spent","expiresAt":1}}"#
        let replacement = #"{"claudeAiOauth":{"accessToken":"replacement","refreshToken":"valid","expiresAt":1}}"#
        try source.writeData(Data(expired.utf8), named: name)
        try Data("""
        #!/bin/sh
        echo attempt >> "${0%/*}/attempts"
        f="$CLAUDE_CONFIG_DIR/.credentials.json"
        /usr/bin/grep -q '"refreshToken":"valid"' "$f" || exit 1
        printf '%s' '{"claudeAiOauth":{"accessToken":"renewed","refreshToken":"next","expiresAt":4102444800000}}' > "$f"
        exec /bin/sleep 30
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let logins = SharedLogins()
        func renew() { logins.refreshClaudeIfDue(workspace: workspace, loginHome: home, executable: executable) }
        renew()
        renew()
        XCTAssertEqual(try String(contentsOf: attempts, encoding: .utf8), "attempt\n")
        try source.writeData(Data(replacement.utf8), named: name)
        renew()
        renew()
        XCTAssertEqual(try String(contentsOf: attempts, encoding: .utf8), "attempt\nattempt\n")
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, secret: { _, _ in nil })
        let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude").read(name, limit: 4096)
        XCTAssertEqual(try claudeOAuth(copy)["accessToken"] as? String, "renewed")
    }

    /// Bots hold no refresh token, so the host renews the login it keeps, once, and every bot gets the new access token.
    func testTheHostRenewsAClaudeLoginOnceAndEveryBotGetsItsNewAccessToken() throws {
        let (home, first, second) = try fixture()
        let soon = Int((Date().timeIntervalSince1970 + 20 * 60) * 1000)
        let login = Data(#"{"claudeAiOauth":{"accessToken":"one","refreshToken":"r1","expiresAt":\#(soon)}}"#.utf8)
        let secret: (String, String) throws -> Data? = { _, _ in login }
        for workspace in [first, second] {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
        }
        // Stands in for Claude Code, which renews a login it finds about to expire when it starts.
        let claude = home.deletingLastPathComponent().appendingPathComponent("claude")
        try Data(#"""
            #!/bin/sh
            f="$CLAUDE_CONFIG_DIR/.credentials.json"
            [ "$CLAUDE_CONFIG_DIR" = "$HOME/.claude" ] || exit 1
            /usr/bin/grep -q '"refreshToken":"r1"' "$f" && printf '%s' '{"claudeAiOauth":{"accessToken":"two","refreshToken":"r2","expiresAt":1}}' > "$f"
            exec /bin/sleep 30
            """#.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: first, loginHome: home, secret: secret) {
            ClaudeLoginRefresh.isDue($0) ? try ClaudeLoginRefresh.refresh($0, executable: claude, timeout: 10) : nil
        })
        for workspace in [first, second] {
            try RestrictedHarnessStorage.exchange(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
        }
        for workspace in [first, second] {
            let copy = try claudeOAuth(WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude").read(".credentials.json", limit: 4096))
            XCTAssertEqual(copy["accessToken"] as? String, "two")
            XCTAssertEqual(copy["refreshToken"] as? String, "")
        }
        // The host keeps the new refresh token for its next renewal, and a renewal that changes nothing is not passed on.
        var kept: String?
        XCTAssertFalse(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: second, loginHome: home, secret: secret) {
            kept = try self.claudeOAuth($0)["refreshToken"] as? String
            return nil
        })
        XCTAssertEqual(kept, "r2")
    }

    /// Claude Code's Keychain command reports no item in the private renewal home,
    /// so its file fallback works without reading or changing the person's Keychain.
    func testARenewalCannotReachTheKeychain() throws {
        let login = Data(#"{"claudeAiOauth":{"accessToken":"one","refreshToken":"r1","expiresAt":1}}"#.utf8)
        let claude = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID())")
        defer { try? FileManager.default.removeItem(at: claude) }
        try Data(#"""
            #!/bin/sh
            [ "$(command -v security)" = "$HOME/bin/security" ] || exit 1
            security find-generic-password -s noodle-test-item >/dev/null 2>&1
            [ "$?" -eq 44 ] || exit 1
            printf '%s' '{"claudeAiOauth":{"accessToken":"two","refreshToken":"r2","expiresAt":1}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
            exec /bin/sleep 30
            """#.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let renewed = try ClaudeLoginRefresh.refresh(login, executable: claude, timeout: 10)
        XCTAssertTrue(String(decoding: try XCTUnwrap(renewed), as: UTF8.self).contains("r2"))
    }

    /// Claude Code clears its login when a refresh is refused, as a bot without the refresh token
    /// would if it tried one. That copy never replaces the shared login, and its bot gets the shared one back.
    func testALoginClaudeCodeClearedNeverReplacesTheSharedOne() throws {
        let (home, first, second) = try fixture()
        let login = Data(#"{"claudeAiOauth":{"accessToken":"one","refreshToken":"r1","expiresAt":1800000000000}}"#.utf8)
        let secret: (String, String) throws -> Data? = { _, _ in login }
        for workspace in [first, second] {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
        }
        let a = try WorkspaceMailbox(workspace: first, path: ".noodle/home/.claude")
        let b = try WorkspaceMailbox(workspace: second, path: ".noodle/home/.claude")
        let handed = try a.read(".credentials.json", limit: 4096)
        try b.writeData(Data(#"{"claudeAiOauth":{"accessToken":"one","refreshToken":"","expiresAt":0}}"#.utf8), named: ".credentials.json")
        for workspace in [second, first, second] {
            try RestrictedHarnessStorage.exchange(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
        }
        XCTAssertEqual(try a.read(".credentials.json", limit: 4096), handed)
        XCTAssertEqual(try b.read(".credentials.json", limit: 4096), handed)
    }

    func testALoginRefreshedInTheKeychainReachesRunningBotsWithoutARestart() throws {
        let (home, first, second) = try fixture()
        var login = Data(#"{"claudeAiOauth":{"accessToken":"first","refreshToken":"one"}}"#.utf8)
        let secret: (String, String) throws -> Data? = { _, _ in login }
        for workspace in [first, second] {
            try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
        }
        // The person's own Claude Code refreshed, spending the token the bots hold.
        login = Data(#"{"claudeAiOauth":{"accessToken":"second","refreshToken":"two"}}"#.utf8)
        for workspace in [first, second] {
            try RestrictedHarnessStorage.exchange(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
            let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude")
            XCTAssertTrue(String(decoding: try copy.read(".credentials.json", limit: 4096), as: UTF8.self).contains("second"))
        }
        // The host's renewal reaches them too while the item is unchanged.
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: first, loginHome: home, secret: secret) { _ in
            Data(#"{"claudeAiOauth":{"accessToken":"renewed","refreshToken":"three"}}"#.utf8)
        })
        for workspace in [first, second] {
            try RestrictedHarnessStorage.exchange(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
            let copy = try claudeOAuth(WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude").read(".credentials.json", limit: 4096))
            XCTAssertEqual(copy["accessToken"] as? String, "renewed")
            XCTAssertEqual(copy["refreshToken"] as? String, "")
        }
    }

    func testFileBackedClaudeRenewalReachesSettingsAndTheNextBot() throws {
        let (home, first, second) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let files = try WorkspaceMailbox(workspace: home, path: ".claude", create: true)
        let name = ".credentials.json"
        let original = Data(#"{"claudeAiOauth":{"accessToken":"expired","refreshToken":"first","expiresAt":1},"other":"keep"}"#.utf8)
        try files.writeData(original, named: name)
        let renewed = Data(#"{"claudeAiOauth":{"accessToken":"usable","refreshToken":"second","expiresAt":4102444800000}}"#.utf8)
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: first, loginHome: home) { _ in renewed })
        let root = home.deletingLastPathComponent().appendingPathComponent("Noodle")
        let inspection = try XCTUnwrap(HarnessLoginInspection(provider: .claudeCode, loginHome: home, storageRoot: root))
        defer { inspection.discard() }
        XCTAssertEqual(try claudeOAuth(Data(contentsOf: inspection.account.appendingPathComponent(name)))["accessToken"] as? String, "usable")
        let persisted = try JSONSerialization.jsonObject(with: files.read(name, limit: 4096)) as? [String: Any]
        XCTAssertEqual(persisted?["other"] as? String, "keep")
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: second, loginHome: home, secret: { _, _ in nil })
        let bot = try WorkspaceMailbox(workspace: second, path: ".noodle/home/.claude")
        XCTAssertEqual(try claudeOAuth(bot.read(name, limit: 4096))["accessToken"] as? String, "usable")
        XCTAssertEqual(try claudeOAuth(bot.read(name, limit: 4096))["refreshToken"] as? String, "")
        try files.writeData(Data(#"{"claudeAiOauth":{"accessToken":"new-sign-in","refreshToken":"third"}}"#.utf8), named: name)
        let changed = try XCTUnwrap(HarnessLoginInspection(provider: .claudeCode, loginHome: home, storageRoot: root))
        defer { changed.discard() }
        XCTAssertEqual(try claudeOAuth(Data(contentsOf: changed.account.appendingPathComponent(name)))["accessToken"] as? String, "new-sign-in")
        files.remove(name)
        XCTAssertNil(HarnessLoginInspection(provider: .claudeCode, loginHome: home, storageRoot: root))
    }

    func testARenewalIsWrittenBackIntoTheKeychainItemOnlyWhenItIsSafe() throws {
        func oauth(_ data: Data) throws -> [String: String] {
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(payload["claudeAiOauth"] as? [String: String])
        }
        let (home, workspace, _) = try fixture()
        var item = Data(#"{"claudeAiOauth":{"accessToken":"first","refreshToken":"one"},"mcpOAuth":{"kept":"yes"}}"#.utf8)
        var writes: [(String, String, Data)] = []
        let secret: (String, String) throws -> Data? = { _, _ in item }
        let write: (String, String, Data) throws -> Void = { service, account, data in writes.append((service, account, data)); item = data }
        func renew(_ renewal: String, writeBack: Bool = true) throws -> Bool {
            try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret,
                                                      writeSecret: writeBack ? write : nil) { _ in Data(renewal.utf8) }
        }
        func exchange() throws {
            try RestrictedHarnessStorage.exchange(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
        }
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, secret: secret)
        let copy = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.claude")

        // Where nobody may write the Keychain, as on a Hub, a renewal stays among the bots.
        XCTAssertTrue(try renew(#"{"claudeAiOauth":{"accessToken":"hub","refreshToken":"hub"}}"#, writeBack: false))
        XCTAssertTrue(writes.isEmpty)
        let inspection = try XCTUnwrap(HarnessLoginInspection(provider: .claudeCode, loginHome: home,
            storageRoot: home.deletingLastPathComponent().appendingPathComponent("Noodle"), secret: secret))
        defer { inspection.discard() }
        XCTAssertEqual(try oauth(Data(contentsOf: inspection.account.appendingPathComponent(".credentials.json"))),
                       ["accessToken": "hub", "refreshToken": ""])
        try exchange()
        XCTAssertEqual(try oauth(copy.read(".credentials.json", limit: 4096)), ["accessToken": "hub", "refreshToken": ""])

        XCTAssertTrue(try renew(#"{"claudeAiOauth":{"accessToken":"second","refreshToken":"two"}}"#))
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.0, "Claude Code-credentials")
        XCTAssertEqual(writes.first?.1, NSUserName())
        XCTAssertEqual(try oauth(item), ["accessToken": "second", "refreshToken": "two"])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: item) as? [String: Any])
        XCTAssertEqual(payload["mcpOAuth"] as? [String: String], ["kept": "yes"], "Only the Claude.ai login is replaced")
        try exchange()
        XCTAssertEqual(writes.count, 1, "The written login is not mistaken for a new sign-in")
        XCTAssertEqual(try oauth(copy.read(".credentials.json", limit: 4096)), ["accessToken": "second", "refreshToken": ""])

        // Nothing malformed, or that kept the old refresh token, is written to the item.
        for bad in [#"{"claudeAiOauth":{"accessToken":"third"}}"#, #"{"claudeAiOauth":{"accessToken":"third","refreshToken":"two"}}"#, "junk"] {
            _ = try renew(bad)
        }
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(try oauth(item), ["accessToken": "second", "refreshToken": "two"])

        // A new sign-in in the Keychain while a renewal runs wins over that renewal.
        XCTAssertTrue(try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: workspace, loginHome: home,
                                                                secret: secret, writeSecret: write) { _ in
            item = Data(#"{"claudeAiOauth":{"accessToken":"new-sign-in","refreshToken":"four"}}"#.utf8)
            return Data(#"{"claudeAiOauth":{"accessToken":"stale","refreshToken":"five"}}"#.utf8)
        })
        XCTAssertEqual(writes.count, 1)
        try exchange()
        XCTAssertEqual(try oauth(copy.read(".credentials.json", limit: 4096)), ["accessToken": "new-sign-in", "refreshToken": ""])
    }

    func testEveryCopiedLoginIsHandedBackAndNotOnlyCodex() throws {
        // Muse, FX and Antigravity rotate refresh tokens in their copies too.
        let cases: [(HarnessProvider, String, String, (String, String) throws -> Data?)] = [
            (.muse, ".config/muse", "auth.json", { _, _ in nil }),
            (.fx, ".fx", "auth.json", { _, _ in Data("fx-session".utf8) }),
            (.antigravity, ".gemini/antigravity-cli", "antigravity-oauth-token", { _, _ in Data("agy-login".utf8) }),
        ]
        for (provider, path, name, secret) in cases {
            let (home, first, second) = try fixture()
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let source = try WorkspaceMailbox(workspace: home, path: path, create: true)
            if provider == .muse {
                try source.writeData(Data(#"{"providers":{"meta":{"storage":"file","access_token":"one"}}}"#.utf8), named: "auth.json")
            }
            for workspace in [first, second] {
                try RestrictedHarnessStorage.prepare(provider: provider, workspace: workspace, loginHome: home, secret: secret)
            }
            let a = try WorkspaceMailbox(workspace: first, path: ".noodle/home/" + path)
            let b = try WorkspaceMailbox(workspace: second, path: ".noodle/home/" + path)
            try a.writeData(Data("refreshed-\(provider.rawValue)".utf8), named: name)
            try RestrictedHarnessStorage.prepare(provider: provider, workspace: first, loginHome: home, secret: secret)
            try RestrictedHarnessStorage.prepare(provider: provider, workspace: second, loginHome: home, secret: secret)
            XCTAssertEqual(try b.read(name, limit: 4096), Data("refreshed-\(provider.rawValue)".utf8), provider.rawValue)
        }
    }

    func testMuseReadsOnlyItsProviderKeychainItemAndKeepsOtherProvidersOut() throws {
        let (home, workspace, _) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".config/muse", create: true)
        try source.writeData(Data(#"{"schema_version":1,"providers":{"meta":{"mechanism":"oauth","storage":"keychain"},"other":{"api_key":"unrelated"}}}"#.utf8), named: "auth.json")
        try RestrictedHarnessStorage.prepare(provider: .muse, workspace: workspace, loginHome: home, secret: { service, account in
            XCTAssertEqual(service, "ai.meta.dev.credentials"); XCTAssertEqual(account, "meta")
            return Data(#"{"secret_schema_version":1,"api_key":"fixture-key","access_token":"fixture-token"}"#.utf8)
        })
        let target = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.config/muse")
        let auth = try JSONSerialization.jsonObject(with: target.read("auth.json", limit: 4096)) as! [String: Any]
        let providers = auth["providers"] as! [String: [String: Any]]
        XCTAssertEqual(Array(providers.keys), ["meta"])
        XCTAssertEqual(providers["meta"]?["storage"] as? String, "file")
        XCTAssertEqual(providers["meta"]?["access_token"] as? String, "fixture-token")
    }

    func testFXImportsSelectedLoginWithoutSharedSkillsHooksOrMCP() throws {
        let (home, workspace, _) = try fixture()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = try WorkspaceMailbox(workspace: home, path: ".fx", create: true)
        try source.writeData(Data(#"{"provider":"gateway","credential_source":"fx_login","hooks":{"run":"private"},"workspaces":{"private":"config"}}"#.utf8), named: "settings.json")
        try source.writeData(Data("private MCP".utf8), named: "mcp.json")
        try RestrictedHarnessStorage.prepare(provider: .fx, workspace: workspace, loginHome: home, secret: { service, account in
            XCTAssertEqual(service, "FX_OAUTH_SESSION_V1"); XCTAssertEqual(account, NSUserName())
            return Data("fixture-login".utf8)
        })
        let target = try WorkspaceMailbox(workspace: workspace, path: ".noodle/home/.fx")
        XCTAssertFalse(target.contains("mcp.json"))
        let settings = try String(decoding: target.read("settings.json", limit: 4096), as: UTF8.self)
        XCTAssertFalse(settings.contains("hooks")); XCTAssertFalse(settings.contains("workspaces"))
        let environment = try RestrictedAgentSandbox.environment(provider: .fx, home: home, workspace: workspace)
        XCTAssertEqual(environment["FX_DISABLE_KEYCHAIN"], "1")
        XCTAssertTrue(try XCTUnwrap(environment["HOME"]).hasPrefix(workspace.path + "/"))
    }

    func testRedirectedPrivateHomeCannotReceiveCredentials() throws {
        let (home, workspace, other) = try fixture()
        let noodle = try WorkspaceMailbox(workspace: workspace, path: ".noodle", create: true)
        try noodle.symlink("home", destination: other.path)
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: home))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent(".codex").path))
    }
}
