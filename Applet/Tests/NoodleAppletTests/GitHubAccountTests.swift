// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import XCTest

@testable import NoodleApplet

/// Connecting the GitHub account noodlets are published to: a code, then the app installed on the account.
final class GitHubAccountTests: XCTestCase {
    @MainActor func testConnectsOnceApprovedAndInstalledOnTheAccountItself() async throws {
        let github = StandIn(), keychain = MemorySecrets()
        // Waiting, asked to slow down, then approved; installed first on nothing, then only on someone else's, then on theirs.
        github.grants = [["error": "authorization_pending"], ["error": "slow_down"], StandIn.token]
        github.installations = [[], ["their-team"], ["their-team", "Mossy-Games"]]
        let account = GitHubAccount(storage: keychain, send: github.send, pause: github.pause)
        XCTAssertNil(account.login)
        var steps: [GitHubAccount.Step] = []
        let watching = account.$step.sink { if let step = $0, steps.last != step { steps.append(step) } }
        defer { watching.cancel() }
        account.connect()
        await account.connecting?.value
        XCTAssertEqual(steps, [.asking, .code("WDJB-MJHT"), .install])
        XCTAssertNil(account.step)
        XCTAssertEqual(account.login, "mossy-games")
        XCTAssertEqual(github.pauses.prefix(3), [5, 5, 10], "GitHub's own pace, slower once asked")
        let kept = try keychain.load("github")
        XCTAssertEqual(kept["login"], "mossy-games")
        XCTAssertEqual(kept["token"], "ghu_secret")
        XCTAssertEqual(kept["refresh"], "ghr_secret")
        let next = GitHubAccount(storage: keychain, send: github.send, pause: github.pause)
        await next.reading?.value
        XCTAssertEqual(next.login, "mossy-games", "Still connected next time")
        XCTAssertTrue(github.requests.filter { $0.url?.host == "github.com" }.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })

        account.disconnect()
        XCTAssertNil(account.login)
        XCTAssertTrue(try keychain.load("github").isEmpty)
    }

    /// macOS may take its time to open the Keychain, or ask the person first, and the app goes on meanwhile.
    @MainActor func testTheKeychainIsNotWaitedForOnTheMainThread() async throws {
        final class Watched: AppletSecretStorage, @unchecked Sendable {
            var onMain: Bool?
            func load(_ account: String) throws -> [String: String] { onMain = Thread.isMainThread; return ["login": "mossy-games"] }
            func save(_ values: [String: String], account: String) throws {}
            func accounts() throws -> [String] { [] }
        }
        let keychain = Watched()
        let account = GitHubAccount(storage: keychain)
        await account.reading?.value
        XCTAssertEqual(keychain.onMain, false)
        XCTAssertEqual(account.login, "mossy-games")
    }

    @MainActor func testNothingIsKeptWhenRefusedExpiredOrCancelled() async throws {
        for (answer, says) in [("access_denied", "You didn’t allow it on GitHub."), ("expired_token", "The code ran out. Try again.")] {
            let github = StandIn(), keychain = MemorySecrets()
            github.grants = [["error": answer]]
            let account = GitHubAccount(storage: keychain, send: github.send, pause: github.pause)
            account.connect()
            await account.connecting?.value
            XCTAssertEqual(account.step, .failed(says))
            XCTAssertNil(account.login)
            XCTAssertTrue(try keychain.load("github").isEmpty)
        }
        // Closed after the code was approved, before the app was installed.
        let github = StandIn(), keychain = MemorySecrets()
        github.grants = [StandIn.token]
        let account = GitHubAccount(storage: keychain, send: github.send, pause: github.pause)
        github.onInstallations = { [weak account] in Task { @MainActor in account?.cancel() } }
        account.connect()
        let connecting = account.connecting
        await connecting?.value
        XCTAssertNil(account.step)
        XCTAssertNil(account.login)
        XCTAssertTrue(try keychain.load("github").isEmpty)
    }

    @MainActor func testALostConnectionWhileWaitingIsNotTheEnd() async throws {
        let github = StandIn()
        github.grants = [nil, StandIn.token]
        github.installations = [["mossy-games"]]
        let account = GitHubAccount(storage: MemorySecrets(), send: github.send, pause: github.pause)
        account.connect()
        await account.connecting?.value
        XCTAssertEqual(account.login, "mossy-games")
    }
}

/// GitHub's answers in order; the last list of installations repeats, and nil is a lost connection.
private final class StandIn: @unchecked Sendable {
    static let token = ["access_token": "ghu_secret", "refresh_token": "ghr_secret", "token_type": "bearer", "expires_in": 28_800] as [String: Any]
    private let lock = NSLock()
    var grants: [[String: Any]?] = []
    var installations: [[String]] = [[]]
    var onInstallations: (@Sendable () -> Void)?
    private(set) var requests: [URLRequest] = []
    private(set) var pauses: [Int] = []

    var pause: GitHubAccount.Pause {
        { seconds in
            self.lock.withLock { self.pauses.append(seconds) }
            try Task.checkCancellation()
            await Task.yield()
        }
    }
    var send: GitHubAccount.Send {
        { request in
            let answer: Any? = self.lock.withLock {
                self.requests.append(request)
                switch request.url!.path {
                case "/login/device/code":
                    return ["device_code": "device", "user_code": "WDJB-MJHT", "expires_in": 899, "interval": 5]
                case "/login/oauth/access_token": return self.grants.removeFirst()
                case "/user": return ["login": "mossy-games"]
                case "/user/installations":
                    self.onInstallations?()
                    let accounts = self.installations.count > 1 ? self.installations.removeFirst() : self.installations[0]
                    return ["installations": accounts.map { ["account": ["login": $0]] }]
                default: return nil
                }
            }
            guard let answer else { throw URLError(.networkConnectionLost) }
            return (try JSONSerialization.data(withJSONObject: answer), 200)
        }
    }
}
