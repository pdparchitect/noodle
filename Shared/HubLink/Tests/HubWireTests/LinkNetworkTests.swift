// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class LinkNetworkTests: XCTestCase {
    private let interfaces = [
        LinkInterfaceAddress(interface: "lo", address: "127.0.0.1"),
        LinkInterfaceAddress(interface: "lo", address: "::1"),
        LinkInterfaceAddress(interface: "lan", address: "192.168.1.20"),
        LinkInterfaceAddress(interface: "lan", address: "2001:db8::20"),
        LinkInterfaceAddress(interface: "vpn", address: "100.64.0.20"),
    ]

    func testLocalAddressesNeverIncludeLoopbackOrLinkLocal() {
        let endpoints = LinkEndpoint.local(port: 5)
        XCTAssertTrue(endpoints.allSatisfy { $0.port == 5 })
        XCTAssertEqual(Set(endpoints).count, endpoints.count)
        for endpoint in endpoints {
            let address = LinkInterfaceAddress(interface: "", address: endpoint.host)
            XCTAssertFalse(address.isLoopback)
            XCTAssertFalse(address.address.hasPrefix("169.254."))
            XCTAssertNil(address.address.range(of: "^fe[89ab][0-9a-f]:", options: .regularExpression))
        }
    }

    func testWildcardPublishesOnlyItsSnapshotWithoutDuplicates() throws {
        let network = LinkNetwork(bindings: [.init(interface: "all", port: 4321)])
        let snapshot = [interfaces[3], interfaces[0], interfaces[2], interfaces[3], interfaces[1]]
        let endpoints = try network.resolve(interfaces: snapshot).flatMap(\.endpoints)
        XCTAssertEqual(endpoints.filter { LinkNetwork.canonicalIP($0.host) != nil }.map(\.host),
                       ["192.168.1.20", "2001:db8::20"])
        XCTAssertTrue(endpoints.allSatisfy { $0.port == 4321 })
        XCTAssertTrue(try network.resolve(interfaces: [interfaces[0]]).flatMap(\.endpoints).isEmpty)
        let restricted = LinkNetwork(bindings: [.init(interface: "lan", port: 4321)])
        let bindings = try restricted.resolve(interfaces: interfaces)
        XCTAssertEqual(bindings.flatMap(\.endpoints), bindings.flatMap(\.advertised))
    }

    func testTheDefaultBindsOnlyLoopbackAndAdvertisesNothingRemote() throws {
        let resolved = try LinkNetwork.localOnly.resolve(interfaces: interfaces)
        XCTAssertEqual(resolved.compactMap(\.host), ["127.0.0.1", "::1"])
        XCTAssertTrue(resolved.allSatisfy { !$0.binding.openRouterPort })
        XCTAssertEqual(resolved.flatMap(\.advertised).map(\.host), ["127.0.0.1", "::1"], "Local clients must be able to pair")
    }

    func testNamesAndIPAddressesResolveToOnlyTheirOwnAddressesAndPorts() throws {
        let network = LinkNetwork(bindings: [.init(interface: "lan", port: 38415), .init(interface: "100.64.0.20", port: 39000)])
        let resolved = try network.resolve(interfaces: interfaces)
        XCTAssertEqual(resolved.compactMap(\.host), ["192.168.1.20", "2001:db8::20", "100.64.0.20"])
        XCTAssertEqual(resolved.flatMap(\.advertised).map(\.port), [38415, 38415, 39000])
    }

    func testAllIsExplicitAndAdvertisesConcreteAddresses() throws {
        let resolved = try LinkNetwork(bindings: [.init(interface: "all", port: 39000)]).resolve(interfaces: interfaces)
        XCTAssertEqual(resolved.count, 1)
        XCTAssertNil(resolved.first?.host)
        XCTAssertEqual(resolved.flatMap(\.advertised).map(\.host), ["192.168.1.20", "2001:db8::20", "100.64.0.20"])
    }

    func testMissingInterfacesUnassignedAddressesAndOverlappingBindingsAreErrors() {
        for bindings: [LinkNetwork.Binding] in [
            [.init(interface: "missing", port: 38415)], [.init(interface: "192.168.1.99", port: 38415)],
            [.init(interface: "all", port: 38415), .init(interface: "vpn", port: 38415)],
            [.init(interface: "lan", port: 38415), .init(interface: "192.168.1.20", port: 38415)],
        ] {
            XCTAssertThrowsError(try LinkNetwork(bindings: bindings).resolve(interfaces: interfaces))
        }
    }

    func testIPv6LiteralsAreMatchedByAddressRatherThanSpelling() throws {
        let resolved = try LinkNetwork(bindings: [.init(interface: "2001:0db8:0:0:0:0:0:20", port: 38415)]).resolve(interfaces: interfaces)
        XCTAssertEqual(resolved.first?.host, "2001:db8::20")
    }

    func testRouterMappingRequiresAnEligibleIPv4Binding() {
        for target in ["127.0.0.1", "::1", "2001:db8::20"] {
            XCTAssertThrowsError(try LinkNetwork(bindings: [.init(interface: target, port: 38415, openRouterPort: true)]).resolve(interfaces: interfaces))
        }
    }
}
