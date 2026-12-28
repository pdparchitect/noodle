// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
@testable import ServerCore
import XCTest

final class ServerNetworkConfigurationTests: XCTestCase {
    func testMissingNetworkMeansLocalhostOnly() throws {
        XCTAssertEqual(try ServerConfiguration(yaml: "name: Local\n").network, .localOnly)
    }

    func testExplicitBindingsAdditionalAddressesAndRouterMapping() throws {
        let configuration = try ServerConfiguration(yaml: """
        network:
          bindings:
            - interface: lan
              port: 38415
              open-router-port: true
            - interface: "fd00::20"
              port: 39000
          addresses:
            - host: noodle.example.com
              port: 443
            - host: other.example.com
              port: 39000
        """)
        XCTAssertEqual(configuration.network.bindings, [.init(interface: "lan", port: 38415, openRouterPort: true),
                                                        .init(interface: "fd00::20", port: 39000)])
        XCTAssertEqual(configuration.network.addresses, [.init(host: "noodle.example.com", port: 443), .init(host: "other.example.com", port: 39000)])
    }

    func testNetworkSettingsMustBeExplicitAndWellFormed() {
        for yaml in ["network: {}", "network:\n  bindings: []", "network:\n  bindings:\n    - interface: all",
                     "network:\n  bindings:\n    - port: 38415", "network:\n  bindings:\n    - interface: all\n      port: 0",
                     "network:\n  bindings:\n    - interface: all\n      port: 38415\n      open-router-port: perhaps",
                     "network:\n  bindings:\n    - interface: all\n      port: 38415\n  addresses:\n    - host: https://bad.example\n      port: 443"] {
            XCTAssertThrowsError(try ServerConfiguration(yaml: yaml), yaml)
        }
    }

    func testOldTopLevelNetworkingIsRefusedWithAMigrationHint() {
        for yaml in ["port: 38415", "address: noodle.example.com"] {
            XCTAssertThrowsError(try ServerConfiguration(yaml: yaml)) { error in
                XCTAssertTrue(error.localizedDescription.contains("network"), error.localizedDescription)
            }
        }
    }

    func testWindowsInterfaceNamesCanContainSpaces() throws {
        let configuration = try ServerConfiguration(yaml: "network:\n  bindings:\n    - interface: Ethernet 2\n      port: 38415\n")
        XCTAssertEqual(configuration.network.bindings.first?.interface, "Ethernet 2")
    }
    func testCheckingReportsUnresolvableBindingsBeforeStartup() throws {
        let configuration = try ServerConfiguration(yaml: "network:\n  bindings:\n    - interface: missing\n      port: 38415\n")
        XCTAssertEqual(configuration.problems(isProgram: { _ in true }, interfaces: [.init(interface: "lo", address: "127.0.0.1")]).count, 1)
    }
}
