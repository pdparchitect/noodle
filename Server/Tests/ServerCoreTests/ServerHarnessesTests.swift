// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
@testable import NoodleRuntime
@testable import ServerCore
import XCTest

/// What `noodlectl harness` says of each login the file names: whether its harness accepts it and whose it
/// is, which plans lend it, how much of its subscription it has used and, from the running server, when one that ran
/// out comes back. The words for usage are Noodle's own on the Mac.
@MainActor final class ServerHarnessesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("harnesses-\(UUID().uuidString)")

    private func configuration() throws -> ServerConfiguration {
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return try ServerConfiguration(yaml: """
        data: \(root.path)
        harnesses:
          claude-code: { path: /bin/false, profiles: [Work] }
          codex: /bin/false
        plans:
          Family:
            harnesses: [claude-code, claude-code/Work]
          Guests:
            harnesses: [claude-code/Work]
        """)
    }

    func testEachLoginTheFileNamesIsListedWithThePlansLendingIt() async throws {
        let configuration = try configuration()
        let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: root))
        let listed = try await ServerHarnesses.statuses(configuration: configuration, logins: logins, returns: nil)
        XCTAssertEqual(listed.map(\.name), ["claude-code", "claude-code/Work", "codex"])
        XCTAssertEqual(listed.map(\.plans), [["Family"], ["Family", "Guests"], []])
        XCTAssertEqual(listed.map(\.signedIn), [false, false, false])
    }

    func testTheRunningServerSaysWhenALoginThatRanOutComesBack() async throws {
        let configuration = try configuration()
        let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: root))
        let back = Date(timeIntervalSince1970: 1_900_000_000)
        let listed = try await ServerHarnesses.statuses(configuration: configuration, logins: logins,
                                                        returns: { provider, _ in provider == .codex ? back : nil })
        XCTAssertEqual(listed.first { $0.name == "codex" }?.usableAgain, back)
        XCTAssertNil(listed.first { $0.name == "claude-code" }?.usableAgain)
    }

    /// Each login on a line: whose it is or how to sign it in, the plans lending it, and each limit as Noodle words it.
    func testTheListReadsAsALineForEachLogin() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let utc = TimeZone(identifier: "UTC")!
        let statuses = [
            ServerLoginStatus(harness: "claude-code", profile: nil, signedIn: true, account: "ada@example.com", plans: ["Family"],
                              windows: [SubscriptionUsageWindow(id: "five_hour", minutes: 300, usedPercent: 42, resetsAt: now.addingTimeInterval(3600))],
                              usableAgain: nil),
            ServerLoginStatus(harness: "claude-code", profile: "Work", signedIn: false, account: nil, plans: [], windows: nil, usableAgain: nil),
            ServerLoginStatus(harness: "codex", profile: nil, signedIn: true, account: nil, plans: ["Family", "Guests"], windows: nil,
                              usableAgain: now.addingTimeInterval(1800)),
        ]
        XCTAssertEqual(ServerHarnesses.text(statuses, now: now, timeZone: utc), """
        claude-code       ada@example.com  Family          5-hour limit: 42% used · Resets in 1 h
        claude-code/Work  not signed in: noodlectl harness login claude-code/Work
        codex             signed in        Family, Guests  out of usage until 08:30
        """)
    }

    /// A login is named as the list and the file name it, `claude-code/Work`, or with --profile.
    func testALoginIsNamedAsTheListNamesIt() {
        XCTAssertEqual(ServerAdminCommands.target(["claude-code/CBK.AI"]), .init(provider: .claudeCode, profile: "CBK.AI"))
        XCTAssertEqual(ServerAdminCommands.target(["codex", "--profile", "Work"]), .init(provider: .codex, profile: "Work"))
        XCTAssertEqual(ServerAdminCommands.target(["claude"]), .init(provider: .claudeCode, profile: nil))
        XCTAssertNil(ServerAdminCommands.target(["claude-code/A", "--profile", "B"]), "One profile, named once")
        XCTAssertNil(ServerAdminCommands.target([]))
        XCTAssertNil(ServerAdminCommands.target(["grok"]))
    }

    func testIncompleteCommandLineLoginCannotSelectTheDefaultAccount() {
        for arguments in [["codex/"], ["/codex"], ["/"], [""], ["codex", "--profile", ""]] {
            XCTAssertNil(ServerAdminCommands.target(arguments), "\(arguments)")
        }
    }
}
