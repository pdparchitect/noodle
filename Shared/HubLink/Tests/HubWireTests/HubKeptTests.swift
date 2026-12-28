// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubWire
import XCTest

final class HubKeptTests: XCTestCase {
    func testADeletedComputerIsNoLongerOfferedOnceTheHubListsTheRest() {
        let kept = UUID(), deleted = UUID()
        var computers = HubKept()
        XCTAssertTrue(computers.mayHave(deleted), "Not listed yet, as while the Hub is out of reach")
        computers.listed([kept, deleted])
        XCTAssertTrue(computers.mayHave(deleted))
        computers.listed([kept])
        XCTAssertFalse(computers.mayHave(deleted))
        XCTAssertTrue(computers.mayHave(kept))
        computers.listed([])
        XCTAssertFalse(computers.mayHave(kept), "The last one was deleted")
    }

    /// Such a Hub's computers still open from their cards.
    func testAHubThatListsNoneHidesNone() {
        var computers = HubKept()
        computers.listed([])
        XCTAssertTrue(computers.mayHave(UUID()))
    }
}
