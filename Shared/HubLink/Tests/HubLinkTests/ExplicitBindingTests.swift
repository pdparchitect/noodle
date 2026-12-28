// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Network)
import Foundation
import HubWire
import Network
@testable import HubLink
import XCTest

final class ExplicitBindingTests: XCTestCase {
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
