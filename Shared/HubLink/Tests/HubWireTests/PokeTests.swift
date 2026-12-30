// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubWire
import XCTest

final class PokeTests: XCTestCase {
    func testOnePokeWaitsForItsAnswer() {
        XCTAssertTrue(Poke.isOffered(lastMessage: nil, unavailable: false))
        XCTAssertTrue(Poke.isOffered(lastMessage: "Two tests to go.", unavailable: false))
        XCTAssertFalse(Poke.isOffered(lastMessage: Poke.message, unavailable: false))
        XCTAssertFalse(Poke.isOffered(lastMessage: nil, unavailable: true))
    }
}
