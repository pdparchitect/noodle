// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class PinOrderTests: XCTestCase {
    func testShownPinsMoveAmongThePlacesTheyHeld() {
        XCTAssertEqual(PinOrder.arranged([1, 2, 3], as: [3, 1, 2]), [3, 1, 2])
        // 2 and 4 are not shown, such as pins a search hides: they stay where they are.
        XCTAssertEqual(PinOrder.arranged([1, 2, 3, 4, 5], as: [5, 1, 3]), [5, 2, 1, 4, 3])
        XCTAssertEqual(PinOrder.arranged([1, 2], as: [9, 2, 2, 1]), [2, 1], "Unknown and repeated ones are left out")
    }

    func testDatesFollowTheOrder() {
        let day = Date(timeIntervalSinceReferenceDate: 100)
        let pins = [1: day, 2: day, 3: day.addingTimeInterval(50)]
        let dates = PinOrder.dates(pins, as: [3, 1, 2])
        XCTAssertEqual(dates.sorted { $0.value < $1.value }.map(\.key), [3, 1, 2])
        XCTAssertEqual(Set(dates.values).count, 3, "Two pinned in the same moment are still told apart")
        XCTAssertEqual(PinOrder.dates(dates, as: [3, 1, 2]), dates, "Nothing moved, nothing changes")
    }
}
