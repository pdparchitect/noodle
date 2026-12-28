// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ProductIdentity
import XCTest

final class PublicHostTests: XCTestCase {
    func testSitesOnTheOpenWebPass() {
        for host in ["example.com", "EXAMPLE.com", "example.com.", "bücher.example", "xn--bcher-kva.example", "local.example.com",
                     "localhost.example.com", "10.example.com", "1.1.1.1", "8.8.8.8", "172.32.0.1", "100.128.0.1"] {
            XCTAssertTrue(PublicHost.isPublic(host), host)
        }
    }

    func testThisDeviceAndItsNetworkNeverPass() {
        for host in ["", ".", "localhost", "localhost.", "app.localhost", "mac.local", "mac.local.", "[::1]", "::1", "fd00::1", "a..b",
                     "127.0.0.1", "127.0.0.1.", "10.0.0.1", "192.168.1.4", "172.16.0.1", "169.254.169.254", "100.100.1.1", "0.0.0.0", "224.0.0.1"] {
            XCTAssertFalse(PublicHost.isPublic(host), host)
            XCTAssertFalse(PublicHost.isPublic(host, allowingNetworkNames: true), host)
        }
    }

    /// Each of these reaches 127.0.0.1 or a private address on some system.
    func testAnAddressWrittenAnotherWayNeverPasses() {
        for host in ["2130706433", "0x7f000001", "127.1", "127.0.1", "0x7f.0.0.1", "127.0.0.0x1", "0177.0.0.1", "010.0.0.1", "192.168.260", "1.2.3.4.5", "256.0.0.1"] {
            XCTAssertFalse(PublicHost.isPublic(host), host)
            XCTAssertFalse(PublicHost.isPublic(host, allowingNetworkNames: true), host)
        }
    }

    func testANameOnlyTheNetworkKnowsPassesOnlyWhereAPersonChoseIt() {
        for host in ["router", "router.", "nas.lan", "wiki.corp", "tools.corp.internal", "printer.home", "hub.home.arpa"] {
            XCTAssertFalse(PublicHost.isPublic(host), host)
            XCTAssertTrue(PublicHost.isPublic(host, allowingNetworkNames: true), host)
        }
    }
}
