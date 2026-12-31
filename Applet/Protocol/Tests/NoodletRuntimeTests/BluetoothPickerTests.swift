// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodletRuntime

@MainActor final class BluetoothPickerTests: XCTestCase {
    func testEmptyPickerOffersHelpAfterTenSecondsAndShowsLateResults() async {
        let choices = NoodletBluetoothChoices(title: "Demo")
        await choices.waitForDevices { delay in
            XCTAssertEqual(delay, .seconds(10))
            XCTAssertEqual(choices.searchMessage, "Looking for devices")
        }
        XCTAssertEqual(choices.searchMessage, "No devices found yet. Make sure your device is on, nearby and not connected elsewhere. Still looking.")
        let id = UUID()
        choices.add(id, named: nil)
        XCTAssertNil(choices.searchMessage)
        choices.add(id, named: "Lamp")
        XCTAssertEqual(choices.devices, [.init(id: id, name: "Lamp")])
    }

    func testEarlyResultsAndCancellationPreventTheHint() async {
        let choices = NoodletBluetoothChoices(title: "Demo")
        await choices.waitForDevices { _ in choices.add(UUID(), named: "Lamp") }
        XCTAssertNil(choices.searchMessage)
        await choices.waitForDevices { _ in XCTFail("Already found a device") }

        let dismissed = NoodletBluetoothChoices(title: "Other")
        await dismissed.waitForDevices { _ in throw CancellationError() }
        XCTAssertEqual(dismissed.searchMessage, "Looking for devices")
    }
}
