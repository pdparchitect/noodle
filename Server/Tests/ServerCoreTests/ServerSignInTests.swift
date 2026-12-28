// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
import Foundation
@testable import ServerCore
import XCTest

/// noodlectl signs Codex in as Noodle Hub does, through the same shared code: it shows just the page and the code,
/// waits, and says which account signed in.
@MainActor final class ServerSignInTests: XCTestCase {
    /// A Codex whose app server says nobody is signed in, offers a device code, then completes as Ada.
    /// Plain sh and its builtins alone, which every system the tests run on has, whatever PATH a harness gets;
    /// methods are matched loosely, as "/" may come escaped.
    private static let standInCodex = #"""
    #!/bin/sh
    signed=no
    while IFS= read -r line; do
      i=${line#*\"id\":}; i=${i%%[!0-9]*}
      case "$line" in
        *login*start*)
          printf '{"id":%s,"result":{"type":"chatgptDeviceCode","verificationUrl":"https://auth.openai.com/codex/device","userCode":"ABCD-1234","loginId":"L1"}}\n' "$i"
          printf '{}' > "$CODEX_HOME/auth.json"
          signed=yes
          printf '{"method":"account/login/completed","params":{"loginId":"L1","success":true}}\n' ;;
        *login*cancel*) printf '{"id":%s,"result":{}}\n' "$i" ;;
        *account*read*)
          if [ "$signed" = yes ]; then printf '{"id":%s,"result":{"account":{"type":"chatgpt","email":"ada@example.com"}}}\n' "$i"
          else printf '{"id":%s,"result":{"account":null,"requiresOpenaiAuth":true}}\n' "$i"; fi ;;
        *initialize*) printf '{"id":%s,"result":{}}\n' "$i" ;;
      esac
    done
    """#

    func testCodexSignsInShowingOnlyThePageAndTheCode() async throws {
        let root = URL(fileURLWithPath: "/tmp/si-\(UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("data"), withIntermediateDirectories: true)
        let codex = root.appendingPathComponent("codex")
        try Data(Self.standInCodex.utf8).write(to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
        let file = root.appendingPathComponent("noodled.yaml")
        try Data("data: \(root.path)/data\nharnesses:\n  codex: { path: \(codex.path), profiles: [Work] }\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        var said: [String] = []
        let code = await ServerAdminCommands.login(["codex/Work"], file: file, say: { said.append($0) })
        XCTAssertEqual(code, 0, said.joined(separator: "\n"))
        XCTAssertEqual(said, [
            "Sign in to codex/Work: open https://auth.openai.com/codex/device and enter ABCD-1234. Waiting…",
            "Signed in to codex/Work as ada@example.com. Bots on it use this login from their next start.",
        ])
    }
}
#endif
