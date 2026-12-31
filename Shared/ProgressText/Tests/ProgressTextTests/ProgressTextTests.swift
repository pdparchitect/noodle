// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ProgressText
import XCTest

final class ProgressTextTests: XCTestCase {
    func testTransfer() {
        let amounts: [(Int64, String)] = [
            (0, "0 B"), (999, "999 B"), (1000, "1 KB"), (999_999, "1.0 MB"),
            (9_900_000, "9.9 MB"), (10_000_000, "10.0 MB"), (99_900_000, "99.9 MB"),
            (100_000_000, "100.0 MB"), (540_400_000, "540.4 MB"), (541_000_000, "541.0 MB"),
            (999_999_999, "1.00 GB"), (1_000_000_000, "1.00 GB"), (2_100_000_000, "2.10 GB"),
            (999_990_000_000, "999.99 GB"), (.max, "9.22 EB"),
        ]
        for (bytes, expected) in amounts {
            let label = ProgressText.amount(bytes, locale: Locale(identifier: "en_US"))
            XCTAssertEqual(label.count, 9)
            XCTAssertEqual(label.trimmingCharacters(in: .whitespaces), expected)
        }
        for bytes in stride(from: Int64(0), through: 2_100_000_000, by: 1_000_000) {
            XCTAssertTrue(ProgressText.transfer(bytes, of: 2_100_000_000).dropFirst(9).hasPrefix(" of "))
        }
        XCTAssertTrue(ProgressText.amount(541_000_000, locale: Locale(identifier: "fr_FR")).hasSuffix("541,0 MB"))
    }

    func testCounts() {
        XCTAssertEqual(ProgressText.items(0), "0 items")
        XCTAssertEqual(ProgressText.items(1), "1 item")
        XCTAssertEqual(ProgressText.items(2), "2 items")
        XCTAssertEqual(ProgressText.items(1, completed: 0), "0 of 1 item")
        XCTAssertEqual(ProgressText.items(1, completed: 1), "1 of 1 item")
        XCTAssertEqual(ProgressText.items(2, completed: 1), "1 of 2 items")
        for item in 0...120 {
            XCTAssertEqual(ProgressText.items(120, completed: item).dropFirst(3), " of 120 items")
        }
    }
}
