// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import XCTest

final class BotSharingSummaryTests: XCTestCase {
    func testOnlyOneHubOpensDirectly() {
        let person = UUID()
        let saved = ["A": Set([person]), "B": Set([person])]
        func summary(_ hubs: [String]) -> BotSharingSummary<String>? {
            BotSharingSummary(hubs) { saved[$0]?.count ?? 0 }
        }
        XCTAssertNil(summary([]))
        XCTAssertEqual(summary(["A"])?.direct, "A")
        XCTAssertEqual(summary(["C"])?.count, 0)
        XCTAssertNil(summary(["A", "B"])?.direct)
        XCTAssertEqual(summary(["A", "B"])?.count, 2)
        XCTAssertEqual(summary(["A", "B"] + (0..<100).map(String.init))?.count, 2)
    }
}
