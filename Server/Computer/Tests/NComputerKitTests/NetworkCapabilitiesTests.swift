// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NComputerKit

/// Containers' networks need CAP_NET_ADMIN, and the iptables ncomputerd runs for them CAP_NET_RAW too; ncomputerd
/// knows whether it holds them from what the kernel says of it.
final class NetworkCapabilitiesTests: XCTestCase {
    func testItReadsWhichCapabilitiesTheProcessHolds() {
        let held = NetworkCapabilities.effective(status: "Name:\tncomputerd\nCapInh:\t0000000000003000\nCapEff:\t0000000000003000\nCapBnd:\t000001ffffffffff\n")
        XCTAssertEqual(held, [12, 13])
        XCTAssertTrue(NetworkCapabilities.canMakeNetworks(holding: held))
        XCTAssertFalse(NetworkCapabilities.canMakeNetworks(holding: NetworkCapabilities.effective(status: "CapEff:\t0000000000001000\n")),
                       "CAP_NET_ADMIN alone cannot run iptables")
        XCTAssertEqual(NetworkCapabilities.effective(status: "CapEff:\t0000000000000000\n"), [])
        XCTAssertEqual(NetworkCapabilities.effective(status: "nothing here"), [])
    }
}
