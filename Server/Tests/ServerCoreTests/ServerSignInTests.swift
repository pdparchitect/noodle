#if os(Linux) || os(macOS)
import Foundation
@testable import ServerCore
import XCTest

/// noodlectl signs Codex in as Noodle Hub does, through the same shared code: it shows just the page and the code,
/// waits, and says which account signed in.
@MainActor final class ServerSignInTests: XCTestCase {
    /// A Codex whose app server says nobody is signed in, offers a device code, then completes as Ada.
    private static let standInCodex = #"""
    #!/usr/bin/env python3
    import json, os, sys
    signed = False
    def say(message):
        sys.stdout.write(json.dumps(message) + "\n"); sys.stdout.flush()
    for line in sys.stdin:
        message = json.loads(line)
        method, ident = message.get("method"), message.get("id")
        if method == "initialize": say({"id": ident, "result": {}})
        elif method == "account/read":
            say({"id": ident, "result": {"account": {"type": "chatgpt", "email": "ada@example.com"}} if signed
                 else {"account": None, "requiresOpenaiAuth": True}})
        elif method == "account/login/start":
            say({"id": ident, "result": {"type": "chatgptDeviceCode", "verificationUrl": "https://auth.openai.com/codex/device",
                                         "userCode": "ABCD-1234", "loginId": "L1"}})
            open(os.path.join(os.environ["CODEX_HOME"], "auth.json"), "w").write("{}")
            signed = True
            say({"method": "account/login/completed", "params": {"loginId": "L1", "success": True}})
        elif method == "account/login/cancel": say({"id": ident, "result": {}})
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
