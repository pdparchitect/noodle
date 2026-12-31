// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import TerminalScreen
import XCTest

/// A bot's activity as `/activity` lists it.
final class ActivityRowsTests: XCTestCase {
    @MainActor func testHeaderChangesWithoutAddingACopyableRow() async {
        let activity = HubBotActivity()
        XCTAssertNil(activityHeading(activity, width: 60))
        activity.take(LinkActivity(lines: [], revision: 1, activityTitle: "Codex · Small · Work (temporary)"))
        XCTAssertEqual(activityHeading(activity, width: 60), "Codex · Small · Work (temporary)")
        XCTAssertEqual(activityHeading(activity, width: 5), "Code…")
        activity.take(LinkActivity(lines: [], revision: 2, activityTitle: "Claude Code\n\u{1b}"))
        XCTAssertEqual(activityHeading(activity, width: 60), "Claude Code ")
        activity.take(LinkActivity(lines: [], revision: 3))
        XCTAssertNil(activityHeading(activity, width: 60))
        XCTAssertTrue(activityRows(activity.lines).isEmpty)
    }

    /// Newest first, so the list keeps up as lines come; each line's output beside its time, on one line.
    func testNewestComesFirstWithItsOutputOnOneLine() {
        let date = Date(timeIntervalSince1970: 1_800_000_000), time = date.formatted(.dateTime.hour().minute().second())
        let (reply, done) = (UUID(), UUID())
        let rows = activityRows([HubActivityLine(id: reply, date: date, title: "Reply", detail: "Good evening.\nHow are you?\n"),
                                 HubActivityLine(id: done, date: date, title: "Done", detail: "")])

        XCTAssertEqual(rows.map { $0.id }, [done, reply])
        XCTAssertEqual(rows.map { $0.title }, ["Done", "Reply"])
        XCTAssertEqual(rows.map { $0.detail }, [time, "\(time) · Good evening. How are you?"])
    }
}
