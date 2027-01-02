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

    /// A Mac Server without network settings listens on 127.0.0.1 and ::1 with one port.
    func testTwoAddressesShareAPortButOneThatIsTakenIsRefused() async throws {
        func local(_ host: String, _ port: UInt16) throws -> LinkServer {
            let listener = try LinkServer(identity: LinkIdentity(), port: port, admits: { _ in false }) { _, _ in .response(Data()) }
            try listener.bind(to: host)
            return listener
        }

        let first = try local("127.0.0.1", 0)
        defer { first.stop() }
        try await first.start()
        let port = try XCTUnwrap(first.port)
        let second = try local("::1", port)
        defer { second.stop() }
        try await second.start()
        XCTAssertEqual(second.port, port)
        do {
            let again = try local("127.0.0.1", port)
            defer { again.stop() }
            try await again.start()
            XCTFail("A second listener got an address that is taken")
        } catch { XCTAssertEqual(error as? LinkListenError, .addressInUse) }
    }

    /// A Hub listens on all addresses and a Server here on this Mac's own. Whichever comes second must hear that the port
    /// is taken, or the Server would quietly get what was meant for the Hub.
    func testAHubOnAllAddressesAndAServerOnOneNeverShareAPort() async throws {
        func server(_ host: String?, _ port: UInt16) throws -> LinkServer {
            let listener = try LinkServer(identity: LinkIdentity(), port: port, admits: { _ in false }) { _, _ in .response(Data()) }
            try listener.bind(to: host)
            return listener
        }
        func refused(_ host: String?, _ port: UInt16, line: UInt = #line) async throws {
            let late = try server(host, port)
            defer { late.stop() }
            do {
                try await late.start()
                XCTFail("\(host ?? "All") got a port that is taken", line: line)
            } catch { XCTAssertEqual(error as? LinkListenError, .addressInUse, line: line) }
        }

        for host in ["127.0.0.1", "::1"] {
            let hub = try server(nil, 0)
            try await hub.start()
            try await refused(host, try XCTUnwrap(hub.port))
            hub.stop()

            let own = try server(host, 0)
            try await own.start()
            try await refused(nil, try XCTUnwrap(own.port))
            own.stop()
        }
    }

    /// Quit and opened again, a Hub gets its port back at once, though a device was connected until then.
    func testAHubStartsAgainOnItsPortWhileOldConnectionsClose() async throws {
        let identity = LinkIdentity()
        func hub(_ port: UInt16) throws -> LinkServer {
            try LinkServer(identity: identity, port: port, admits: { _ in true }) { _, request in .response(request) }
        }
        var running = try hub(0)
        try await running.start()
        let port = try XCTUnwrap(running.port)
        for round in 1...10 {
            let (answer, _) = try await LinkClient.exchange(Data("hello".utf8), identity: LinkIdentity(), hubKey: identity.publicKey,
                                                            endpoints: [LinkEndpoint(host: "127.0.0.1", port: port)])
            XCTAssertEqual(answer, Data("hello".utf8))
            running.stop()
            running = try hub(port)
            do { try await running.start() } catch { return XCTFail("Round \(round): \(error)") }
            XCTAssertEqual(running.port, port)
        }
        running.stop()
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
