// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(Windows)
import Foundation
@testable import HubLink
import HubWire
import XCTest

final class DualStackTests: XCTestCase {
    func testAtMostSixDistinctAddressesWithAlternatingFamilies() {
        let six = ["::1", "::1", "::2", "::3", "::4"]
        let four = (1...8).map { "192.0.2.\($0)" }
        XCTAssertEqual(HubAddressRace.ordered(ipv6: six, ipv4: four),
                       ["::1", four[0], "::2", four[1], "::3", four[2]])
        XCTAssertEqual(HubAddressRace.ordered(ipv6: [], ipv4: four), Array(four.prefix(6)))
        XCTAssertEqual(HubAddressRace.ordered(ipv6: six, ipv4: []), ["::1", "::2", "::3", "::4"])
    }

    private actor Inbox {
        var received: [Data] = []
        func accept(_ bytes: Data) -> LinkReply {
            received.append(bytes)
            return .response(bytes)
        }
    }

    func testOneRequestByNameWithEitherFamilyListening() async throws {
        guard Set(HubAddressRace("localhost").addresses) == ["::1", "127.0.0.1"] else { throw XCTSkip("Requires dual-stack localhost") }
        for address in ["127.0.0.1", "::1"] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let hub = LinkIdentity(), device = LinkIdentity(), inbox = Inbox()
            let listener = try QUICListener.listen(certificates: folder)(hub, 0, { $0 == device.publicKey }) { _, data in
                await inbox.accept(data)
            }
            try listener.bind(to: address)
            try await listener.start()
            defer { listener.stop() }
            let endpoint = LinkEndpoint(host: "localhost", port: try XCTUnwrap(listener.port))
            let message = Data(UUID().uuidString.utf8)
            let reply = try await LinkClient.exchange(message, identity: device, hubKey: hub.publicKey,
                                                      endpoints: [endpoint], timeout: .seconds(4))
            XCTAssertEqual(reply.endpoint, endpoint)
            XCTAssertEqual(reply.response, message)
            try await Task.sleep(for: .milliseconds(350))
            let received = await inbox.received
            XCTAssertEqual(received, [message])
        }
    }

    func testSilentFirstAddressDoesNotHoldUpIPv4() throws {
        let routes = HubAddressRace("localhost")
        guard Set(routes.addresses) == ["::1", "127.0.0.1"] else { throw XCTSkip("Requires dual-stack localhost") }
        XCTAssertEqual(routes.addresses.first, "::1")
        let reply = DispatchSemaphore(value: 0)
        let start = ContinuousClock.now
        routes.start { address in
            if address == "::1" {
                // Simulate a handshake with no reply. Only the fallback timer can start IPv4.
                XCTAssertEqual(reply.wait(timeout: .now() + 3), .success)
                return false
            }
            XCTAssertEqual(address, "127.0.0.1")
            XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .milliseconds(200))
            reply.signal()
            return true
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
    }
}
#endif
