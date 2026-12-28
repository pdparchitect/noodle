// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

/// The server keeps what its bots use in a SQLite ledger on every system it runs on, Windows included, where it once
/// kept nothing: saved usage reads back by day, and anything that goes wrong says what SQLite said.
final class ServerUsageLedgerTests: XCTestCase {
    func testUsageIsSavedAndReadBackOnThisSystem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let ledger = try UsageLedger(url: root.appendingPathComponent("usage.sqlite"))
        let now = Date()
        try ledger.record(UsageSample(date: now, agentID: UUID(), agentName: "Alfred", harness: "codex", model: "gpt-5",
                                      tokens: UsageTokens(input: 1200), costUSD: nil))
        let days = try ledger.days(from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(86_400))
        XCTAssertEqual(days.reduce(0) { $0 + $1.tokens.total }, 1200)
        let again = try UsageLedger(url: root.appendingPathComponent("usage.sqlite"))
        XCTAssertEqual(try again.days(from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(86_400)).count, 1,
                       "A second connection reads it too")
    }
}
