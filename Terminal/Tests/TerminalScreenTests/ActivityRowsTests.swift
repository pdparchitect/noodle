// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import TerminalScreen
import XCTest

/// A bot's activity as `/activity` lists it.
final class ActivityRowsTests: XCTestCase {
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
