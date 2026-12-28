// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodleCore
import NoodleHubClient
import XCTest

/// The bot editor offers a Hub bot the efforts its Hub lists for the chosen model.
final class LinkModelHarnessTests: XCTestCase {
    func testAHubModelKeepsTheEffortsItsHubLists() {
        let model = LinkModel(id: "gpt-5.5", name: "GPT-5.5",
                              efforts: [LinkEffort(id: "low", name: "Low"), LinkEffort(id: "xhigh", name: "Extra High")],
                              defaultEffort: "low").harnessModel

        XCTAssertEqual(model.id, "gpt-5.5")
        XCTAssertEqual(model.displayName, "GPT-5.5")
        XCTAssertEqual(model.supportedEfforts.map(\.id), ["low", "xhigh"])
        XCTAssertEqual(model.defaultEffort, "low")
    }

    func testAHubModelWithoutEffortsOffersNone() {
        let model = LinkModel(id: "custom", name: "custom").harnessModel

        XCTAssertTrue(model.supportedEfforts.isEmpty)
        XCTAssertEqual(model.defaultEffort, "")
    }
}
