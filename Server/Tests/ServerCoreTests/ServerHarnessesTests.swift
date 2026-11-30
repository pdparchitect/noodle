import Foundation
import NoodleCore
@testable import NoodleRuntime
@testable import ServerCore
import XCTest

/// What `noodlectl harnesses list` says of each login the file names: whether it is signed in, which plans lend it,
/// and, from the running server, how much of its subscription it has used and when it comes back.
@MainActor final class ServerHarnessesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("harnesses-\(UUID().uuidString)")

    private func configuration() throws -> ServerConfiguration {
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return try ServerConfiguration(yaml: """
        data: \(root.path)
        harnesses:
          claude-code: { path: /bin/sh, profiles: [Work] }
          codex: /bin/sh
        plans:
          Family:
            harnesses: [claude-code, claude-code/Work]
          Guests:
            harnesses: [claude-code/Work]
        """)
    }

    func testEachLoginTheFileNamesIsListedWithThePlansLendingIt() throws {
        let configuration = try configuration()
        let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: root))
        let listed = try ServerHarnesses.statuses(configuration: configuration, logins: logins, usage: nil)
        XCTAssertEqual(listed.map(\.name), ["claude-code", "claude-code/Work", "codex"])
        XCTAssertEqual(listed.map(\.plans), [["Family"], ["Family", "Guests"], []])
        XCTAssertEqual(listed.map(\.signedIn), [false, false, false])
        XCTAssertTrue(listed.allSatisfy { $0.windows == nil }, "Usage is the running server's to say")
    }

    func testTheRunningServerSaysHowMuchOfEachSubscriptionIsUsed() throws {
        let configuration = try configuration()
        let profiles = HarnessProfileStore(root: root)
        let logins = ServerLogins(configuration: configuration, profiles: profiles)
        let work = try logins.login(.claudeCode, profile: "Work")
        let resets = Date(timeIntervalSince1970: 1_900_000_000)
        let store = SubscriptionUsageStore(defaults: UserDefaults(suiteName: "harnesses-\(UUID())")!)
        store.record(SubscriptionUsage(windows: [SubscriptionUsageWindow(id: "five_hour", minutes: 300, usedPercent: 42, resetsAt: resets)],
                                       updatedAt: Date()), provider: .claudeCode, profile: work.id)
        let listed = try ServerHarnesses.statuses(configuration: configuration, logins: logins, usage: .init(
            windows: { provider, profile in store.usage(provider, profile: profile)?.windows ?? [] },
            returns: { provider, profile in provider == .codex ? resets : nil }))
        let entry = try XCTUnwrap(listed.first { $0.name == "claude-code/Work" })
        XCTAssertEqual(entry.windows?.first?.usedPercent, 42)
        XCTAssertEqual(entry.windows?.first?.minutes, 300)
        XCTAssertEqual(entry.windows?.first?.resetsAt, resets)
        XCTAssertEqual(listed.first { $0.name == "codex" }?.usableAgain, resets, "Out of usage until then")
        XCTAssertEqual(listed.first { $0.name == "claude-code" }?.windows, [], "Signed in or not, nothing reported yet")
    }

    /// Each login on a line: signed in or how to sign in, the plans lending it, and each window's use and reset.
    func testTheListReadsAsALineForEachLogin() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00 UTC
        let utc = TimeZone(identifier: "UTC")!
        let statuses = [
            ServerLoginStatus(harness: "claude-code", profile: nil, signedIn: true, plans: ["Family"],
                              windows: [.init(minutes: 300, usedPercent: 42, resetsAt: now.addingTimeInterval(3600)),
                                        .init(minutes: 10080, usedPercent: 13.4, resetsAt: now.addingTimeInterval(3 * 86400))],
                              usableAgain: nil),
            ServerLoginStatus(harness: "claude-code", profile: "Work", signedIn: false, plans: [], windows: [], usableAgain: nil),
            ServerLoginStatus(harness: "codex", profile: nil, signedIn: true, plans: ["Family", "Guests"], windows: [],
                              usableAgain: now.addingTimeInterval(1800)),
        ]
        XCTAssertEqual(ServerHarnesses.text(statuses, now: now, timeZone: utc), """
        claude-code       signed in  Family          5 hours 42%, resets 09:00 · week 13%, resets Jan 18 08:00
        claude-code/Work  not signed in: noodlectl harnesses login claude-code/Work
        codex             signed in  Family, Guests  out of usage until 08:30
        """)
        XCTAssertTrue(ServerHarnesses.text(statuses.map { var s = $0; s.windows = nil; return s }, now: now, timeZone: utc)
            .hasPrefix("claude-code       signed in  Family          usage: noodled is not running"))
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
}
