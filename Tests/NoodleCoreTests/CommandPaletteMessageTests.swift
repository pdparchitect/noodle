// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import XCTest

/// Who `@James have a look` goes to.
final class CommandPaletteMessageTests: XCTestCase {
    private func recipients(_ text: String, _ entries: [CommandPaletteEntry<String>]) -> [String]? {
        CommandPalette.message(in: text, to: entries)?.recipients.map(\.id)
    }

    func testTheLongerNameCounts() {
        let entries = ["Ann", "Ann Lee"].map { CommandPaletteEntry(id: $0, kind: .bot, title: $0) }
        XCTAssertEqual(recipients("@Ann Lee hello", entries), ["Ann Lee"])
        XCTAssertEqual(recipients("@Ann hello", entries), ["Ann"])
    }

    /// An archived or suspended bot gets nothing, and neither does another whose name its own starts with.
    func testAMessageToABotThatTakesNoneGoesToNobodyElse() {
        let entries = [CommandPaletteEntry(id: "Ann", kind: .bot, title: "Ann"),
                       CommandPaletteEntry(id: "Ann Lee", kind: .bot, title: "Ann Lee", takesMessages: false)]
        XCTAssertNil(recipients("@Ann Lee hello", entries))
        XCTAssertEqual(recipients("@Ann hello", entries), ["Ann"])
    }
}
