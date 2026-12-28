// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

/// Every host asks a harness about a throwaway copy of a login, without its refresh token: a harness answering may
/// renew or sign out what it runs on, and only Noodle's own renewal may change a login it shares with bots.
final class HarnessLoginInspectionTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("inspection-\(UUID().uuidString)")

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, to path: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func testAClaudeCodeLoginIsAskedAboutAsACopyWithoutItsRefreshToken() throws {
        let login = #"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":4102444800000}}"#
        try write(login, to: "home/.claude/.credentials.json")
        // Pointed at its own folder, Claude Code keeps whose the login is there.
        try write(#"{"oauthAccount":{"emailAddress":"ada@example.com"}}"#, to: "home/.claude/.claude.json")
        let copy = try XCTUnwrap(HarnessLoginInspection(provider: .claudeCode, loginHome: root.appendingPathComponent("home")))
        defer { copy.discard() }

        XCTAssertEqual(copy.environment["HOME"], copy.home.path)
        let folder = try XCTUnwrap(copy.environment["CLAUDE_CONFIG_DIR"])
        let copied = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: folder + "/.credentials.json"))) as? [String: Any]
        let oauth = try XCTUnwrap(copied?["claudeAiOauth"] as? [String: Any])
        XCTAssertEqual(oauth["accessToken"] as? String, "a")
        XCTAssertEqual(oauth["refreshToken"] as? String, "", "Nothing asked about the copy can spend the login's token")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/.claude.json"), "The copy says whose the login is")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("home/.claude/.credentials.json"), encoding: .utf8), login)

        copy.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.home.path))
    }

    /// On a Mac, a Claude Code profile's login is in its Keychain item; the copy is still a file.
    func testAClaudeCodeLoginInTheKeychainIsCopiedToo() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        let item = #"{"claudeAiOauth":{"accessToken":"k","refreshToken":"r","expiresAt":4102444800000}}"#
        let copy = try XCTUnwrap(HarnessLoginInspection(provider: .claudeCode, loginHome: root.appendingPathComponent("home"),
                                                        secret: { service, _ in service == "Claude Code-credentials" ? Data(item.utf8) : nil }))
        defer { copy.discard() }
        let text = try String(contentsOfFile: try XCTUnwrap(copy.environment["CLAUDE_CONFIG_DIR"]) + "/.credentials.json", encoding: .utf8)
        XCTAssertTrue(text.contains(#""accessToken":"k""#))
        XCTAssertFalse(text.contains(#""refreshToken":"r""#))
    }

    #if !os(Windows)
    func testClaudeStatusDoesNotReportAnExpiredAccessTokenAsSignedIn() throws {
        try write("""
        #!/bin/sh
        # Status may clear its disposable copy while answering.
        printf '%s' '{"claudeAiOauth":{"expiresAt":0}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        printf '%s' '{"loggedIn":true,"email":"ada@example.com"}'
        """, to: "claude")
        let claude = root.appendingPathComponent("claude")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let environment = ["HOME": root.appendingPathComponent("home").path,
                           "CLAUDE_CONFIG_DIR": root.appendingPathComponent("home/.claude").path]
        // auth status reports the saved sign-in even though API calls on this token fail with 401.
        try write(#"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":1}}"#,
                  to: "home/.claude/.credentials.json")
        let expired = try ClaudeAccountStatus.read(executable: claude, environment: environment)
        XCTAssertFalse(expired.loggedIn)
        XCTAssertNil(expired.email)

        try write(#"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":4102444800000}}"#,
                  to: "home/.claude/.credentials.json")
        let current = try ClaudeAccountStatus.read(executable: claude, environment: environment)
        XCTAssertTrue(current.loggedIn)
        XCTAssertEqual(current.email, "ada@example.com")
    }
    #endif

    func testACodexLoginIsAskedAboutAsACopyWithoutItsRefreshToken() throws {
        let login = #"{"tokens":{"access_token":"a","refresh_token":"r","id_token":"i"}}"#
        try write(login, to: "home/.codex/auth.json")
        let copy = try XCTUnwrap(HarnessLoginInspection(provider: .codex, loginHome: root.appendingPathComponent("home")))
        defer { copy.discard() }
        let folder = try XCTUnwrap(copy.environment["CODEX_HOME"])
        let text = try String(contentsOfFile: folder + "/auth.json", encoding: .utf8)
        XCTAssertTrue(text.contains(#""access_token":"a""#))
        XCTAssertTrue(text.contains(#""refresh_token":"""#))
        XCTAssertTrue(try String(contentsOfFile: folder + "/config.toml", encoding: .utf8).contains(#"cli_auth_credentials_store = "file""#))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("home/.codex/auth.json"), encoding: .utf8), login)
    }

    /// A copy that is the Codex login as it is, as on Windows, gives what Codex renewed on it back to the login, but
    /// only a complete login: Codex is ended at once when asked, and a renewal cut off mid-write, or one without a
    /// refresh token, would replace the login with one that cannot sign in. A login whose refresh token is empty is the
    /// login as it is on every host, which lets this run on all of them.
    func testOnlyACompleteCodexRenewalGoesBackToTheLogin() throws {
        let login = #"{"tokens":{"access_token":"old","refresh_token":"","id_token":"i"}}"#
        let renewed = #"{"tokens":{"access_token":"new","refresh_token":"next","id_token":"i"}}"#
        let cases: [(String, String)] = [
            (String(renewed.prefix(40)), "cut off"),
            (#"{"tokens":{"access_token":"new","id_token":"i"}}"#, "without a refresh token"),
            (#"{"tokens":{"access_token":"new","refresh_token":"","id_token":"i"}}"#, "with an empty refresh token"),
            (#"{"tokens":{"access_token":"new","refresh_token":null,"id_token":"i"}}"#, "with no refresh token"),
            (#"["tokens"]"#, "not a login"),
        ]
        for (written, what) in cases {
            try write(login, to: "home/.codex/auth.json")
            let copy = try XCTUnwrap(HarnessLoginInspection(provider: .codex, loginHome: root.appendingPathComponent("home")))
            try Data(written.utf8).write(to: copy.account.appendingPathComponent("auth.json"))
            copy.discard()
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("home/.codex/auth.json"), encoding: .utf8), login,
                           "A renewal \(what) leaves the login alone")
        }
        let copy = try XCTUnwrap(HarnessLoginInspection(provider: .codex, loginHome: root.appendingPathComponent("home")))
        try Data(renewed.utf8).write(to: copy.account.appendingPathComponent("auth.json"))
        copy.discard()
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("home/.codex/auth.json"), encoding: .utf8), renewed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.home.path))
    }

    func testThereIsNoCopyOfALoginNobodySignedInTo() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        XCTAssertNil(HarnessLoginInspection(provider: .claudeCode, loginHome: root.appendingPathComponent("home")))
        XCTAssertNil(HarnessLoginInspection(provider: .codex, loginHome: root.appendingPathComponent("home")))
        XCTAssertNil(HarnessLoginInspection(provider: .copilot, loginHome: root.appendingPathComponent("home")))
        XCTAssertNil(HarnessLoginInspection(provider: .grokBuild, loginHome: root.appendingPathComponent("home")))
        // Copilot writes its configuration before anyone signs in; only a signed-in GitHub login counts.
        try write(#"{"storeTokenPlaintext": true}"#, to: "home/.copilot/settings.json")
        try write("// Copilot's configuration\n{\"firstLaunchAt\": \"2026-12-25\"}", to: "home/.copilot/config.json")
        XCTAssertNil(HarnessLoginInspection(provider: .copilot, loginHome: root.appendingPathComponent("home")))
    }

    /// Copilot keeps its login in its configuration file when told to keep it out of the system's keyring, as every
    /// login home Noodle makes tells it: the copy holds that file and the setting, and Copilot is pointed at it.
    func testACopilotLoginIsAskedAboutAsACopy() throws {
        let config = """
        // User settings belong in settings.json.
        {"lastLoggedInUser": {"host": "https://github.com", "login": "ada"}, "copilotTokens": {"https://github.com:ada": "gho_fixture"}}
        """
        try write(config, to: "home/.copilot/config.json")
        let copy = try XCTUnwrap(HarnessLoginInspection(provider: .copilot, loginHome: root.appendingPathComponent("home")))
        defer { copy.discard() }
        let folder = try XCTUnwrap(copy.environment["COPILOT_HOME"])
        XCTAssertEqual(copy.environment["HOME"], copy.home.path)
        XCTAssertEqual(copy.account.path, folder)
        XCTAssertEqual(try String(contentsOfFile: folder + "/config.json", encoding: .utf8), config)
        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: folder + "/settings.json"))) as? [String: Any]
        XCTAssertEqual(settings?["storeTokenPlaintext"] as? Bool, true)
    }

    #if !os(Windows)
    /// Copilot is asked whether its login works by opening a session on the copy, as the Mac's Agent Host asks it; the
    /// account is the GitHub login its configuration names. Without the harness, sign-in stays unknown.
    @MainActor func testCopilotIsAskedAboutItsCopy() async throws {
        try write(#"{"lastLoggedInUser": {"host": "https://github.com", "login": "ada"}}"#, to: "home/.copilot/config.json")
        try write("""
        #!/bin/sh
        read request
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        read request
        if [ -f "$COPILOT_HOME/config.json" ] && [ "$COPILOT_HOME" != "$REAL_HOME/.copilot" ]; then
          printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s","models":{"availableModels":[{"modelId":"gpt-5","name":"GPT-5"}],"currentModelId":"gpt-5"}}}'
        else
          printf '%s\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}'
        fi
        read request
        """, to: "copilot")
        let copilot = root.appendingPathComponent("copilot")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copilot.path)
        let home = root.appendingPathComponent("home")
        let environment = ["HOME": home.path, "COPILOT_HOME": home.appendingPathComponent(".copilot").path,
                           "REAL_HOME": home.path, "PATH": "/usr/bin:/bin"]
        let signedIn = await HarnessLoginReading.read(.copilot, loginHome: home, storageRoot: root, program: copilot.path,
                                                      environment: environment)
        XCTAssertEqual(signedIn.signedIn, true)
        XCTAssertEqual(signedIn.account, "ada")
        let unknown = await HarnessLoginReading.read(.copilot, loginHome: home, storageRoot: root, program: nil, environment: environment)
        XCTAssertNil(unknown.signedIn)

        try FileManager.default.removeItem(at: home.appendingPathComponent(".copilot/config.json"))
        let signedOut = await HarnessLoginReading.read(.copilot, loginHome: home, storageRoot: root, program: copilot.path,
                                                       environment: environment)
        XCTAssertEqual(signedOut.signedIn, false)
    }
    #endif

    /// GitHub's tokens in the person's environment take the place of the login Copilot saved, and gh's login is
    /// Copilot's last resort: its sign-in and its status check run without the tokens, and the status check finds gh's
    /// folder in the copy's empty home, which HOME alone does not move on Windows. Other harnesses keep them.
    @MainActor func testCopilotIsAskedWithoutGitHubsTokensOrGhsLogin() async throws {
        let profiles = HarnessProfileStore(root: root.appendingPathComponent("Workspace"))
        let login = try profiles.defaultProfile(.copilot)
        let person = ["GH_TOKEN": "gh", "GITHUB_TOKEN": "github", "COPILOT_GITHUB_TOKEN": "copilot", "PATH": "/usr/bin:/bin",
                      "GH_CONFIG_DIR": root.appendingPathComponent("person/gh").path]
        let tokens = ["GH_TOKEN", "GITHUB_TOKEN", "COPILOT_GITHUB_TOKEN"]
        let signIn = profiles.environment(login, over: person)
        XCTAssertEqual(tokens.filter { signIn[$0] != nil }, [], "Copilot signs in without them")
        XCTAssertEqual(signIn["PATH"], "/usr/bin:/bin")
        XCTAssertEqual(profiles.environment(try profiles.defaultProfile(.claudeCode), over: person)["GH_TOKEN"], "gh")

        #if !os(Windows)
        // A stand-in that says what it was run with, then that nobody is signed in.
        let seen = root.appendingPathComponent("seen")
        try write("""
        #!/bin/sh
        env > '\(seen.path)'
        read request
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        read request
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}'
        read request
        """, to: "copilot")
        let copilot = root.appendingPathComponent("copilot")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copilot.path)
        try FileManager.default.createDirectory(at: profiles.accountHome(login), withIntermediateDirectories: true)
        try Data(#"{"lastLoggedInUser": {"host": "https://github.com", "login": "ada"}}"#.utf8)
            .write(to: profiles.accountHome(login).appendingPathComponent("config.json"))
        let reading = await HarnessLoginReading.read(.copilot, loginHome: profiles.loginHome(login), storageRoot: root,
                                                     program: copilot.path, environment: signIn)
        XCTAssertEqual(reading.signedIn, false)
        let lines = try String(contentsOf: seen, encoding: .utf8).split(separator: "\n").map(String.init)
        let child = Dictionary(lines.compactMap { line in line.firstIndex(of: "=").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) } }) { a, _ in a }
        XCTAssertEqual(tokens.filter { child[$0] != nil }, [], "Copilot's status is checked without them")
        let home = try XCTUnwrap(child["HOME"])
        XCTAssertTrue(home.contains("noodle-login-"), home)
        XCTAssertEqual(child["GH_CONFIG_DIR"], home, "gh's login is looked for in the copy's empty home")
        #endif
    }

    /// Grok Build renews its login itself and locks auth.json while it does, so it is never asked about a copy, where a
    /// renewal would be lost and the login left holding a spent refresh token.
    func testThereIsNoCopyOfAGrokBuildLogin() throws {
        try write(#"{"access_token":"a","refresh_token":"r"}"#, to: "home/.grok/auth.json")
        XCTAssertNil(HarnessLoginInspection(provider: .grokBuild, loginHome: root.appendingPathComponent("home")))
    }

    /// An xAI key or another auth file in the person's environment takes the place of the login Grok Build saved: its
    /// sign-in and its status check run without them, and without Grok updating itself. Other harnesses keep them.
    func testGrokBuildIsAskedWithoutXAIsKeys() throws {
        let profiles = HarnessProfileStore(root: root.appendingPathComponent("Workspace"))
        let login = try profiles.defaultProfile(.grokBuild)
        let person = ["XAI_API_KEY": "x", "grok_code_xai_api_key": "g", "GROK_AUTH": "a", "GROK_AUTH_PATH": "/elsewhere/auth.json",
                      "PATH": "/usr/bin:/bin"]
        let signIn = profiles.environment(login, over: person)
        XCTAssertEqual(signIn.keys.filter { person[$0] != nil }, ["PATH"])
        XCTAssertEqual(signIn["GROK_HOME"], profiles.accountHome(login).path)
        XCTAssertEqual(signIn["GROK_DISABLE_AUTOUPDATER"], "1")
        XCTAssertEqual(profiles.environment(try profiles.defaultProfile(.claudeCode), over: person)["XAI_API_KEY"], "x")
    }

    /// A bot's Grok Build is started as the Mac's Agent Host starts it, from arguments every host builds the same way.
    func testGrokBuildsArgumentsAreTheMacs() {
        XCTAssertEqual(GrokProtocol.arguments(model: nil, effort: nil), ["agent", "--no-leader", "stdio"])
        XCTAssertEqual(GrokProtocol.arguments(model: "grok-build", effort: "xhigh"),
                       ["agent", "--no-leader", "--model", "grok-build", "--reasoning-effort", "xhigh", "stdio"])
        XCTAssertNil(GrokProtocol.arguments(model: nil, effort: "max"))
        XCTAssertNil(GrokProtocol.arguments(model: "--yolo", effort: nil))
    }

    #if !os(Windows)
    /// Grok Build is asked whether its login works as the Mac's Agent Host asks it, over ACP on the login itself, so what
    /// it renews meanwhile stays: signed out, it starts its own sign-in instead of answering, so silence is signed out.
    /// Without auth.json nobody is signed in, and Grok is not asked; without the harness, sign-in stays unknown.
    @MainActor func testGrokBuildIsAskedOnItsOwnLoginWhichKeepsWhatItRenews() async throws {
        let profiles = HarnessProfileStore(root: root.appendingPathComponent("Workspace"))
        let login = try profiles.defaultProfile(.grokBuild)
        let auth = profiles.accountHome(login).appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: profiles.accountHome(login), withIntermediateDirectories: true)
        try Data(#"{"access_token":"old","refresh_token":"spent-by-renewing"}"#.utf8).write(to: auth)
        let seen = root.appendingPathComponent("seen")
        // A stand-in that renews the login it was pointed at while it answers, and says what it was run with.
        try write("""
        #!/bin/sh
        env > '\(seen.path)'
        read request
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"_meta":{"modelState":{"currentModelId":"grok-build","availableModels":[{"modelId":"grok-build","name":"Grok Build"}]}}}}'
        read request
        if [ "$1 $2 $3" = "agent --no-leader stdio" ] && [ -f "$GROK_HOME/auth.json" ]; then
          printf '%s' '{"access_token":"new","refresh_token":"next"}' > "$GROK_HOME/auth.json"
          printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{}}'
        fi
        read request
        """, to: "grok")
        let grok = root.appendingPathComponent("grok")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: grok.path)
        let environment = profiles.environment(login, over: ["XAI_API_KEY": "x", "PATH": "/usr/bin:/bin"])
        let signedIn = await HarnessLoginReading.read(.grokBuild, loginHome: profiles.loginHome(login), storageRoot: root,
                                                      program: grok.path, environment: environment)
        XCTAssertEqual(signedIn.signedIn, true)
        XCTAssertEqual(try String(contentsOf: auth, encoding: .utf8), #"{"access_token":"new","refresh_token":"next"}"#,
                       "What Grok renewed is the login's")
        let lines = try String(contentsOf: seen, encoding: .utf8).split(separator: "\n").map(String.init)
        let child = Dictionary(lines.compactMap { line in line.firstIndex(of: "=").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) } }) { a, _ in a }
        XCTAssertEqual(child["GROK_HOME"], profiles.accountHome(login).path)
        XCTAssertNil(child["XAI_API_KEY"])
        XCTAssertEqual(child["GROK_DISABLE_AUTOUPDATER"], "1")

        let unknown = await HarnessLoginReading.read(.grokBuild, loginHome: profiles.loginHome(login), storageRoot: root, program: nil,
                                                     environment: environment)
        XCTAssertNil(unknown.signedIn)
        try FileManager.default.removeItem(at: auth)
        try FileManager.default.removeItem(at: seen)
        let signedOut = await HarnessLoginReading.read(.grokBuild, loginHome: profiles.loginHome(login), storageRoot: root,
                                                       program: grok.path, environment: environment)
        XCTAssertEqual(signedOut.signedIn, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: seen.path), "Nobody signed in: Grok is not asked")
    }
    #endif
}
