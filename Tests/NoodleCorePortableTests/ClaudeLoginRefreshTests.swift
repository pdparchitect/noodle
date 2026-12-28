// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
import Foundation
import NoodleCore
import XCTest

/// Renewing a Claude Code login ends the Claude Code it ran once the new login is written, from whatever thread:
/// on Linux one started from a Dispatch or Swift task thread starts with nearly every signal blocked, SIGTERM too.
final class ClaudeLoginRefreshTests: XCTestCase {
    #if os(macOS)
    func testRenewalUsesFileStorageWhenTheKeychainHasNoItem() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("refresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = folder.appendingPathComponent("claude")
        // An unavailable security command is a storage failure in Claude Code, which prevents refresh.
        // An absent item permits its file fallback. No command here may reach the real Keychain.
        try Data("""
        #!/bin/sh
        [ "$(command -v security)" = "$HOME/bin/security" ] || exit 1
        for action in find-generic-password add-generic-password delete-generic-password; do
            security "$action" -s noodle-test-item >/dev/null 2>&1
            [ "$?" -eq 44 ] || exit 1
        done
        printf '%s' '{"claudeAiOauth":{"accessToken":"new","refreshToken":"next","expiresAt":4102444800000}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        exec /bin/sleep 30
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let login = Data(#"{"claudeAiOauth":{"accessToken":"old","refreshToken":"first","expiresAt":1}}"#.utf8)

        XCTAssertNotNil(try ClaudeLoginRefresh.refresh(login, executable: claude, timeout: 3))
    }
    #endif

    func testARenewalEndsItsClaudeCodeFromAnyThread() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("refresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = folder.appendingPathComponent("claude")
        // Renews at once, then lingers, as a Claude Code that keeps running after it wrote the new login.
        try Data("""
        #!/bin/sh
        printf '%s' '{"claudeAiOauth":{"accessToken":"new","refreshToken":"next","expiresAt":4102444800000}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        exec /bin/sleep 30
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let login = Data(#"{"claudeAiOauth":{"accessToken":"old","refreshToken":"first","expiresAt":1}}"#.utf8)

        let done = expectation(description: "renewed")
        var renewed: Data?
        let started = Date()
        DispatchQueue.global().async {
            renewed = try? ClaudeLoginRefresh.refresh(login, executable: claude)
            done.fulfill()
        }
        wait(for: [done], timeout: 25)
        XCTAssertNotNil(renewed)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "Its Claude Code ran on after the renewal")
    }
}
#endif
