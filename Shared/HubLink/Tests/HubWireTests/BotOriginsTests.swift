// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

/// A list of bots to add to a group names where each runs only when they run in more than one place.
final class BotOriginsTests: XCTestCase {
    func testBotsFromOnePlaceAreNotLabelled() {
        let ada = UUID(), theo = UUID()
        XCTAssertEqual(BotOrigins.labels([ada: "Omarchy M1 Pro", theo: "Omarchy M1 Pro"]), [:])
        XCTAssertEqual(BotOrigins.labels([ada: "This Mac"]), [:])
        XCTAssertEqual(BotOrigins.labels([UUID: String]()), [:])
    }

    func testBotsFromSeveralPlacesAreEachLabelled() {
        let ada = UUID(), theo = UUID(), james = UUID()
        let places = [ada: "This Mac", theo: "Omarchy M1 Pro", james: "Omarchy M1 Pro"]
        XCTAssertEqual(BotOrigins.labels(places), places)
    }
}
