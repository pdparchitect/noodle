// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import XCTest

final class RouterGatewayTests: XCTestCase {
    func testLinuxRoutesChooseTheRequestedInterfaceAndLowestDefaultMetric() {
        let routes = """
        Iface Destination Gateway Flags RefCnt Use Metric Mask MTU Window IRTT
        lan 00000000 0101A8C0 0003 0 0 100 00000000 0 0 0
        vpn 00000000 01004064 0003 0 0 50 00000000 0 0 0
        bad 00000000 00000000 0001 0 0 1 00000000 0 0 0
        lan 0001A8C0 00000000 0001 0 0 0 00FFFFFF 0 0 0
        """
        XCTAssertEqual(RouterGateway.linux(routes, interface: nil), "100.64.0.1")
        XCTAssertEqual(RouterGateway.linux(routes, interface: "lan"), "192.168.1.1")
        XCTAssertNil(RouterGateway.linux(routes, interface: "missing"))
    }
}
