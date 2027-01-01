// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Network)
import Foundation
import HubWire
import Network
@testable import HubLink
import XCTest

final class ExplicitBindingTests: XCTestCase {
    func testExplicitAddressWithAFixedPortStarts() async throws {
        func local(_ port: UInt16) throws -> LinkServer {
            let listener = try LinkServer(identity: LinkIdentity(), port: port, admits: { _ in false }) { _, _ in .response(Data()) }
            try listener.bind(to: "::1")
            return listener
        }

        let first = try local(0)
        defer { first.stop() }
        try await first.start()
        let port = try XCTUnwrap(first.port)
        first.stop()

        let second = try local(port)
        defer { second.stop() }
        try await second.start()
        XCTAssertEqual(second.port, port)
    }

    func testAppleTransportRestrictsItsLocalEndpointBeforeStarting() throws {
        let listener = try LinkServer(identity: LinkIdentity(), port: 38415, admits: { _ in false }, handler: { _, _ in .response(Data()) })
        try listener.bind(to: "127.0.0.1")
        XCTAssertEqual(listener.parameters.requiredLocalEndpoint, .hostPort(host: "127.0.0.1", port: 38415))
        try listener.bind(to: "::1")
        XCTAssertEqual(listener.parameters.requiredLocalEndpoint, .hostPort(host: "::1", port: 38415))
        XCTAssertThrowsError(try listener.bind(to: "localhost"))
        try listener.bind(to: nil)
        XCTAssertNil(listener.parameters.requiredLocalEndpoint)
    }
}
#endif
