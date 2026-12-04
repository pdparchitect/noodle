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

    func testThereIsNoCopyOfALoginNobodySignedInTo() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        XCTAssertNil(HarnessLoginInspection(provider: .claudeCode, loginHome: root.appendingPathComponent("home")))
        XCTAssertNil(HarnessLoginInspection(provider: .codex, loginHome: root.appendingPathComponent("home")))
    }
}
