// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class HarnessSetupTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-setup-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testAccountStates() throws {
        XCTAssertEqual(try CodexAccountResponse.status(["account": ["type": "chatgpt"], "requiresOpenaiAuth": true]), .authenticated)
        XCTAssertEqual(try CodexAccountResponse.status(["account": ["type": "apiKey"]]), .authenticated)
        XCTAssertEqual(try CodexAccountResponse.status(["account": NSNull(), "requiresOpenaiAuth": true]), .unauthenticated)
        XCTAssertEqual(try CodexAccountResponse.status(["account": NSNull(), "requiresOpenaiAuth": false]), .notRequired)
    }

    func testUnsupportedAccountResponseIsNotTreatedAsSignedOut() {
        XCTAssertThrowsError(try CodexAccountResponse.status([:]))
        XCTAssertThrowsError(try CodexAccountResponse.status(["account": NSNull()]))
        XCTAssertThrowsError(try CodexAccountResponse.status(["account": "unexpected", "requiresOpenaiAuth": true]))
    }

    func testSignInURLMustBeOfficialHTTPSDeviceEndpoint() throws {
        let valid: [String: Any] = ["type": "chatgptDeviceCode", "verificationUrl": "https://auth.openai.com/codex/device", "userCode": "TEST-1234"]
        XCTAssertEqual(try CodexAccountResponse.challenge(valid).code, "TEST-1234")
        for url in ["http://auth.openai.com/codex/device", "https://example.com/codex/device", "https://auth.openai.com.evil.test/codex/device", "https://auth.openai.com/other", "https://user@auth.openai.com/codex/device"] {
            var result = valid
            result["verificationUrl"] = url
            XCTAssertThrowsError(try CodexAccountResponse.challenge(result))
        }
    }

    @MainActor func testOfficialInstallationGuide() {
        let guide = CodexSetupProvider(codexHome: root).installationGuide
        XCTAssertEqual(guide.command, "curl -fsSL https://chatgpt.com/codex/install.sh | sh")
        XCTAssertEqual(guide.documentationURL.host, "learn.chatgpt.com")
    }

    func testExternalInstallCheckNeverEnablesBundledFallbackInDebug() throws {
        let bundled = root.appendingPathComponent("ChatGPT.app/Contents/Resources/codex")
        let external = root.appendingPathComponent(".codex/packages/standalone/current/bin/codex")
        for url in [bundled, external] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        var discovery = HarnessDiscovery(homeDirectory: root, applicationsDirectory: root,
            executableSearchDirectories: [], environment: ["NOODLE_SIMULATE_NO_HARNESSES": "1"])
        #if DEBUG
        XCTAssertFalse(discovery.discover(.codex).isAvailable)
        discovery.checkExternalInstallationDuringSimulation(.codex)
        XCTAssertEqual(discovery.discover(.codex).executablePath, external.path)
        try FileManager.default.removeItem(at: external)
        XCTAssertFalse(discovery.discover(.codex).isAvailable)
        #else
        XCTAssertEqual(discovery.discover(.codex).executablePath, external.path)
        #endif
    }

    func testExtendedHostRejectsArbitraryOrUnsignedExecutable() throws {
        XCTAssertThrowsError(try CodexExecutableTrust.executable(at: "/bin/sh", home: root))
        let executable = root.appendingPathComponent(".local/bin/codex")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not signed".utf8).write(to: executable)
        XCTAssertThrowsError(try CodexExecutableTrust.executable(at: executable.path, home: root))
        XCTAssertThrowsError(try ClaudeExecutableTrust.executable(at: "/bin/sh", home: root))
    }

    func testClaudeNativeLayoutsStillRequireAnthropicsSignature() throws {
        let home = root.resolvingSymlinksInPath()
        let bin = home.appendingPathComponent(".local/bin/claude")
        let versions = home.appendingPathComponent(".local/share/claude/versions")
        let version = versions.appendingPathComponent("2.1.351")
        let files = FileManager.default
        try files.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: versions, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: bin, withDestinationURL: version)
        let unsigned = "Claude Code’s Anthropic signature could not be verified."
        let unsupported = "The Claude Code installation layout is unsupported or redirected."
        func expect(_ message: String, line: UInt = #line) {
            XCTAssertThrowsError(try ClaudeExecutableTrust.executable(at: bin.path, home: home), line: line) {
                XCTAssertEqual($0.localizedDescription, message, line: line)
            }
        }
        try Data("unsigned".utf8).write(to: version)
        expect(unsigned)
        try files.removeItem(at: version)

        let bundle = "bundles/2.1.351@f4f43b9b4fde.f52aa19f/claude.app/Contents/MacOS/claude"
        for (target, error) in [
            (bundle, unsigned),
            (bundle.replacingOccurrences(of: "2.1.351", with: "2.1.350"), unsupported),
            (bundle.replacingOccurrences(of: "claude.app", with: "other.app"), unsupported),
            (bundle.replacingOccurrences(of: "bundles/", with: "elsewhere/"), unsupported),
            (bundle.replacingOccurrences(of: "f4f43b9b4fde.f52aa19f", with: "invalid"), unsupported),
        ] {
            let executable = versions.appendingPathComponent(target)
            try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("unsigned".utf8).write(to: executable)
            try files.createSymbolicLink(atPath: version.path, withDestinationPath: target)
            expect(error)
            try files.removeItem(at: version)
        }
    }

    func testOfficialClaudeCodeNativeInstallWhenFixtureProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["NOODLE_TEST_CLAUDE_EXECUTABLE"] else {
            throw XCTSkip("Set NOODLE_TEST_CLAUDE_EXECUTABLE to the official native Claude Code link.")
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let executable = try ClaudeExecutableTrust.executable(at: path, home: home)
        XCTAssertEqual(executable, URL(fileURLWithPath: path).resolvingSymlinksInPath())
        let report = try HarnessVersionInspection.inspect(provider: .claudeCode, executable: executable,
            environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TMPDIR": root.path])
        XCTAssertNotNil(report.installedVersion)
        XCTAssertNil(report.checkError)
        XCTAssertNil(report.compatibilityIssue)
    }

    @MainActor func testStatusUsesAccountRPCWithoutStartingATurn() async throws {
        let executable = root.appendingPathComponent("fake-codex")
        let script = """
        #!/bin/sh
        IFS= read -r line
        printf '%s\\n' '{"id":1,"result":{}}'
        IFS= read -r line
        IFS= read -r line
        case "$line" in
          *account*read*) printf '%s\\n' '{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}' ;;
          *) exit 2 ;;
        esac
        while IFS= read -r line; do :; done
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let provider = CodexSetupProvider(codexHome: root)
        let status = try await provider.status(for: HarnessInstallation(provider: .codex, executablePath: executable.path))
        XCTAssertEqual(status, .unauthenticated)
    }

    @MainActor func testStatusOnAMacThatNeverRanCodexReportsSignedOut() async throws {
        let executable = root.appendingPathComponent("fake-codex")
        // As Codex does, refuse an account folder that does not exist.
        let script = """
        #!/bin/sh
        [ -d "$CODEX_HOME" ] || exit 1
        IFS= read -r line
        printf '%s\\n' '{"id":1,"result":{}}'
        IFS= read -r line
        IFS= read -r line
        printf '%s\\n' '{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}'
        while IFS= read -r line; do :; done
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let provider = CodexSetupProvider(codexHome: root.appendingPathComponent("home/.codex"))
        let status = try await provider.status(for: HarnessInstallation(provider: .codex, executablePath: executable.path))
        XCTAssertEqual(status, .unauthenticated)
    }

    @MainActor func testRealCodexReportsSignedOutOnAMacThatNeverRanItWhenFixtureProvided() async throws {
        guard let path = ProcessInfo.processInfo.environment["NOODLE_TEST_CODEX_EXECUTABLE"] else {
            throw XCTSkip("Set NOODLE_TEST_CODEX_EXECUTABLE to a verified Codex binary to check real account RPC.")
        }
        try CodexExecutableTrust.verifySignature(URL(fileURLWithPath: path), identifier: "codex")
        let provider = CodexSetupProvider(codexHome: root.appendingPathComponent("home/.codex"))
        let status = try await provider.status(for: HarnessInstallation(provider: .codex, executablePath: path))
        XCTAssertEqual(status, .unauthenticated)
    }

    @MainActor func testMissingInstallationDoesNotStartAccountProcess() async {
        let provider = CodexSetupProvider(codexHome: root)
        do {
            _ = try await provider.status(for: HarnessInstallation(provider: .codex, executablePath: nil))
            XCTFail("Expected missing installation error")
        } catch { XCTAssertEqual(error.localizedDescription, "Install the harness first.") }
    }

    @MainActor func testSignInCompletionRechecksAccountAndIgnoresOtherLoginIDs() async throws {
        let executable = try makeSignInHarness(completes: true)
        let provider = CodexSetupProvider(codexHome: root)
        var displayedCode: String?
        let status = try await provider.signIn(for: HarnessInstallation(provider: .codex, executablePath: executable.path)) {
            displayedCode = $0.code
        }
        XCTAssertEqual(displayedCode, "TEST-1234")
        XCTAssertEqual(status, .authenticated)
    }

    @MainActor func testSignInStartsWhenTheStoredAccountCannotBeRead() async throws {
        let executable = try makeSignInHarness(completes: true, unreadableAccount: true)
        let provider = CodexSetupProvider(codexHome: root)
        var displayedCode: String?
        let status = try await provider.signIn(for: HarnessInstallation(provider: .codex, executablePath: executable.path)) {
            displayedCode = $0.code
        }
        XCTAssertEqual(displayedCode, "TEST-1234")
        XCTAssertEqual(status, .authenticated)
    }

    @MainActor func testSignInStartsANewLoginEvenWhenOneIsStored() async throws {
        // A stored login can be dead on the server while still reading as signed in.
        let executable = try makeSignInHarness(completes: true, signedIn: true)
        let provider = CodexSetupProvider(codexHome: root)
        var displayedCode: String?
        let status = try await provider.signIn(for: HarnessInstallation(provider: .codex, executablePath: executable.path)) {
            displayedCode = $0.code
        }
        XCTAssertEqual(displayedCode, "TEST-1234")
        XCTAssertEqual(status, .authenticated)
    }

    @MainActor func testRefreshAsksCodexToRefreshAndStatusDoesNot() async throws {
        let executable = root.appendingPathComponent("fake-refresh-codex")
        let script = #"""
        #!/bin/sh
        while IFS= read -r line; do
          case "$line" in
            *'"refreshToken":true'*) printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt"},"requiresOpenaiAuth":true}}' ;;
            *account*read*) printf '%s\n' '{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}' ;;
            *'"id":1'*) printf '%s\n' '{"id":1,"result":{}}' ;;
          esac
        done
        """#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let provider = CodexSetupProvider(codexHome: root)
        let installation = HarnessInstallation(provider: .codex, executablePath: executable.path)
        let refreshed = try await provider.refresh(for: installation)
        let status = try await provider.status(for: installation)
        XCTAssertEqual(refreshed, .authenticated)
        XCTAssertEqual(status, .unauthenticated)
    }

    @MainActor func testStatusErrorIncludesTheHarnessReason() async throws {
        let executable = try makeSignInHarness(completes: false, unreadableAccount: true)
        let provider = CodexSetupProvider(codexHome: root)
        do {
            _ = try await provider.status(for: HarnessInstallation(provider: .codex, executablePath: executable.path))
            XCTFail("Expected an account error")
        } catch { XCTAssertTrue(error.localizedDescription.contains("refresh token was already used"), error.localizedDescription) }
    }

    @MainActor func testWaitingSignInCanBeCancelled() async throws {
        let executable = try makeSignInHarness(completes: false)
        let provider = CodexSetupProvider(codexHome: root)
        let displayed = expectation(description: "Device code displayed")
        let operation = Task {
            try await provider.signIn(for: HarnessInstallation(provider: .codex, executablePath: executable.path)) { _ in displayed.fulfill() }
        }
        await fulfillment(of: [displayed], timeout: 5)
        operation.cancel()
        do { _ = try await operation.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    @MainActor func testRealCodexReportsSignedOutForAnEmptyAccountHomeWhenFixtureProvided() async throws {
        guard let path = ProcessInfo.processInfo.environment["NOODLE_TEST_CODEX_EXECUTABLE"] else {
            throw XCTSkip("Set NOODLE_TEST_CODEX_EXECUTABLE to a verified Codex binary to check real account RPC.")
        }
        try CodexExecutableTrust.verifySignature(URL(fileURLWithPath: path), identifier: "codex")
        let provider = CodexSetupProvider(codexHome: root)
        let status = try await provider.status(for: HarnessInstallation(provider: .codex, executablePath: path))
        XCTAssertEqual(status, .unauthenticated)
    }

    func testOfficialStandaloneSymlinksAndExtendedTrustWhenFixtureProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["NOODLE_TEST_INSTALLED_HOME"] else {
            throw XCTSkip("Set NOODLE_TEST_INSTALLED_HOME to a temporary home populated by the official installer.")
        }
        let home = URL(fileURLWithPath: path)
        let discovery = HarnessDiscovery(homeDirectory: home, applicationsDirectory: root,
            executableSearchDirectories: [], environment: [:])
        let installation = discovery.discover(.codex)
        let executable = try XCTUnwrap(installation.executablePath)
        XCTAssertTrue(executable.hasSuffix("/.codex/packages/standalone/current/bin/codex"))
        let trusted = try CodexExecutableTrust.executable(at: executable, home: home)
        XCTAssertEqual(trusted, URL(fileURLWithPath: executable).resolvingSymlinksInPath())
        let shellCommand = home.appendingPathComponent(".local/bin/codex")
        XCTAssertEqual(try CodexExecutableTrust.executable(at: shellCommand.path, home: home), trusted)
    }

    private func makeSignInHarness(completes: Bool, unreadableAccount: Bool = false, signedIn: Bool = false) throws -> URL {
        let executable = root.appendingPathComponent("fake-login-codex")
        let script = #"""
        #!/bin/sh
        signed_in=\#(signedIn ? 1 : 0)
        while IFS= read -r line; do
          case "$line" in
            *account*read*)
              if [ "$signed_in" = 1 ]; then
                printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt"},"requiresOpenaiAuth":true}}'
              elif [ "\#(unreadableAccount ? "yes" : "no")" = yes ]; then
                printf '%s\n' '{"id":2,"error":{"code":-32603,"message":"refresh token was already used"}}'
              else
                printf '%s\n' '{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}'
              fi ;;
            *account*login*start*)
              printf '%s\n' '{"id":3,"result":{"type":"chatgptDeviceCode","loginId":"test-login","verificationUrl":"https://auth.openai.com/codex/device","userCode":"TEST-1234"}}'
              printf '%s\n' '{"method":"account/login/completed","params":{"loginId":"unrelated","success":false}}'
              if [ "\#(completes ? "yes" : "no")" = yes ]; then
                signed_in=1
                printf '%s\n' '{"method":"account/login/completed","params":{"loginId":"test-login","success":true}}'
              fi ;;
            *'"id":1'*) printf '%s\n' '{"id":1,"result":{}}' ;;
          esac
        done
        """#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    @MainActor func testCodexRenewalThatTimedOutBeforeStartingCannotSpendAReplacementLogin() async throws {
        let home = try XCTUnwrap(root)
        let files = try WorkspaceMailbox(workspace: home, path: ".codex", create: true)
        let executable = home.appendingPathComponent("codex")
        try Data("""
        #!/bin/sh
        echo launched > "$CODEX_HOME/attempt"
        echo '{}' > "$CODEX_HOME/auth.json"
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let due = Data(#"{"tokens":{"refresh_token":"expired"},"last_refresh":"2000-01-01T00:00:00Z"}"#.utf8)
        try files.writeData(due, named: "auth.json")
        var completion: DispatchSemaphore?
        let logins = SharedLogins(waitForCodex: { done in completion = done; return .timedOut })
        // Hold the main actor until the calling thread has run out of time and the user has signed in again.
        logins.refreshCodexIfDue(loginHome: home, executable: executable, environment: ["HOME": home.path])
        let replacement = Data(#"{"tokens":{"refresh_token":"replacement"},"last_refresh":"2099-01-01T00:00:00Z"}"#.utf8)
        try files.writeData(replacement, named: "auth.json")
        let done = try XCTUnwrap(completion)
        let settled = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: done.wait(timeout: .now() + 5) == .success)
            }
        }
        XCTAssertTrue(settled)
        XCTAssertFalse(files.contains("attempt"))
        XCTAssertEqual(try files.read("auth.json", limit: 4096), replacement)
    }

    /// Waits for the Codex process itself to end, however it is ended. A shell's own SIGTERM trap is not reliable: one that
    /// arrives just as the shell goes back to `read` waits for the next line, and the renewal's SIGKILL a second later then
    /// ends the shell before the trap has said anything.
    func testCodexTimeoutStopsAnAlreadyRunningRenewal() async throws {
        let home = try XCTUnwrap(root)
        let files = try WorkspaceMailbox(workspace: home, path: ".codex", create: true)
        let executable = home.appendingPathComponent("codex")
        try Data(#"""
        #!/bin/sh
        echo $$ > "$CODEX_HOME/pid"
        while IFS= read -r line; do
          case "$line" in
            *'"id":1'*) echo '{"id":1,"result":{}}' ;;
            *'"refreshToken":true'*) touch "$CODEX_HOME/refreshing" ;;
          esac
        done
        """#.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let due = Data(#"{"tokens":{"refresh_token":"due"},"last_refresh":"2000-01-01T00:00:00Z"}"#.utf8)
        try files.writeData(due, named: "auth.json")
        let refreshing = DispatchSemaphore(value: 0)
        let changes = try files.observeChanges(on: .global()) {
            if files.contains("refreshing") { refreshing.signal() }
        }
        defer { changes.cancel() }
        let stopped = expectation(description: "Codex process terminates after the caller times out")
        var exit: DispatchSourceProcess?
        let logins = SharedLogins(waitForCodex: { _ in
            XCTAssertEqual(refreshing.wait(timeout: .now() + 5), .success)
            // Watched from while it surely runs, waiting for the answer to its refresh.
            let said = (try? files.read("pid", limit: 32)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            if let pid = pid_t(said.trimmingCharacters(in: .whitespacesAndNewlines)) {
                let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
                source.setEventHandler { stopped.fulfill() }
                source.resume()
                exit = source
            } else {
                XCTFail("Codex did not say which process it is")
            }
            return .timedOut
        })
        await Task.detached {
            logins.refreshCodexIfDue(loginHome: home, executable: executable, environment: ["HOME": home.path])
        }.value
        await fulfillment(of: [stopped], timeout: 5)
        exit?.cancel()
    }

    func testCodexRenewsAReplacementLoginDuringTheFailedLoginsCooldown() async throws {
        let home = try XCTUnwrap(root)
        let files = try WorkspaceMailbox(workspace: home, path: ".codex", create: true)
        let executable = home.appendingPathComponent("codex")
        try Data(#"""
        #!/bin/sh
        while IFS= read -r line; do
          case "$line" in
            *'"id":1'*) echo '{"id":1,"result":{}}' ;;
            *'"refreshToken":true'*)
              echo attempt >> "$CODEX_HOME/attempts"
              if /usr/bin/grep -q replacement "$CODEX_HOME/auth.json"; then
                echo '{"tokens":{"access_token":"renewed"},"last_refresh":"2099-01-01T00:00:00Z"}' > "$CODEX_HOME/auth.json"
                echo '{"id":2,"result":{"account":{"type":"chatgpt"},"requiresOpenaiAuth":true}}'
              else
                echo '{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}'
              fi ;;
          esac
        done
        """#.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let logins = SharedLogins()
        for token in ["spent", "replacement"] {
            try files.writeData(Data(#"{"tokens":{"refresh_token":"\#(token)"},"last_refresh":"2000-01-01T00:00:00Z"}"#.utf8), named: "auth.json")
            for _ in 0..<2 {
                await Task.detached {
                    logins.refreshCodexIfDue(loginHome: home, executable: executable, environment: ["HOME": home.path])
                }.value
            }
            let attempts = try files.read("attempts", limit: 100)
            XCTAssertEqual(String(decoding: attempts, as: UTF8.self), token == "spent" ? "attempt\n" : "attempt\nattempt\n")
        }
        XCTAssertFalse(CodexLoginRefresh.isDue(try files.read("auth.json", limit: 4096)))
    }

    func testCodexLoginRefreshIsDueADayBeforeCodexWouldRefreshItSelf() {
        func login(_ refreshed: String) -> Data {
            Data(#"{"auth_mode":"chatgpt","tokens":{"refresh_token":"secret"},"last_refresh":"\#(refreshed)"}"#.utf8)
        }
        let now = ISO8601DateFormatter().date(from: "2026-09-25T10:00:00Z")!
        XCTAssertTrue(CodexLoginRefresh.isDue(login("2026-09-15T09:28:55.521160Z"), now: now))
        XCTAssertTrue(CodexLoginRefresh.isDue(login("2026-09-18T10:00:00Z"), now: now))
        XCTAssertFalse(CodexLoginRefresh.isDue(login("2026-09-18T10:00:01.5Z"), now: now))
        // An API key login, or one Codex never refreshed, is left alone.
        XCTAssertFalse(CodexLoginRefresh.isDue(Data(#"{"OPENAI_API_KEY":"sk"}"#.utf8), now: now))
        XCTAssertFalse(CodexLoginRefresh.isDue(Data("not json".utf8), now: now))
    }
}
