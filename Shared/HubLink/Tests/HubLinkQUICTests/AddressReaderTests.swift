// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import HubWire
import XCTest

@MainActor final class AddressReaderTests: XCTestCase {
    private actor Service: LinkPushTransport {
        let reply: Data?
        var requests = 0
        init(_ record: PushAddress?) throws { reply = try record.map(JSONEncoder().encode) }
        func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
            requests += 1
            XCTAssertEqual(url.path, "/v1/address/lookup")
            XCTAssertEqual(timeout, 2)
            guard let reply else { return (404, Data("Not found".utf8)) }
            return (200, reply)
        }
    }

    func testOnlyTheIntendedPairingAcceptsAFreshAuthenticatedHint() throws {
        let now = Date(), hub = LinkIdentity(), publisher = LinkAddressPublisher()
        let reader = try publisher.reader
        let endpoint = LinkEndpoint(host: "192.0.2.87", port: 40001)
        let record = try publisher.publish([endpoint, .init(host: "192.168.1.2", port: 8000),
                                            .init(host: "studio.local", port: 8000), .init(host: "127.0.0.1", port: 8000)],
                                           issued: Int64(now.timeIntervalSince1970 * 1000), hub: hub)
        XCTAssertNil(record.blob.range(of: Data(endpoint.host.utf8)))
        XCTAssertNil(record.blob.range(of: hub.publicKey.x963))
        XCTAssertNotEqual(record.slot, hub.publicKey.x963)
        XCTAssertEqual(try reader.open(record, from: hub.publicKey, now: now, after: 0), [endpoint])
        XCTAssertThrowsError(try reader.open(record, from: LinkIdentity().publicKey, now: now, after: 0))
        XCTAssertThrowsError(try LinkAddressPublisher().reader.open(record, from: hub.publicKey, now: now, after: 0))
        XCTAssertThrowsError(try reader.open(record, from: hub.publicKey, now: now.addingTimeInterval(600), after: 0))
        XCTAssertThrowsError(try reader.open(record, from: hub.publicKey, now: now, after: record.issued))
    }

    func testRestartKeepsCurrentRevisionAndRejectsAnOlderOne() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = LinkIdentity(), publisher = LinkAddressPublisher()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let endpoints = [LinkEndpoint(host: "192.0.2.87", port: 40200)]
        let current = try publisher.publish(endpoints, issued: now, hub: hub)
        let stale = try publisher.publish([.init(host: "192.0.2.11", port: 40100)], issued: now - 1, hub: hub)
        let lookup = try HubAddressLookup(directory: directory, transport: Service(current))
        lookup.install(try publisher.reader, for: hub.publicKey)
        let first = await lookup.hints(for: hub.publicKey)
        XCTAssertEqual(first, endpoints)
        let relaunched = try HubAddressLookup(directory: directory, transport: Service(stale))
        let second = await relaunched.hints(for: hub.publicKey)
        XCTAssertEqual(second, endpoints)
    }

    func testOldPushAndDisabledLookupDoNotSupplyRoutes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try Service(nil), hub = LinkIdentity().publicKey
        let lookup = HubAddressLookup(directory: directory, transport: service)
        let empty = await lookup.hints(for: hub)
        XCTAssertTrue(empty.isEmpty)
        lookup.install(try LinkAddressPublisher().reader, for: hub)
        let missing = await lookup.hints(for: hub)
        XCTAssertTrue(missing.isEmpty)
        lookup.forget()
        let after = await lookup.hints(for: hub)
        XCTAssertTrue(after.isEmpty)
        let count = await service.requests
        XCTAssertEqual(count, 1)
    }

    #if os(Linux) || os(Windows)
    func testMissingSlotAsksRestoredHubForNewReaderOnDirectCheckIn() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = LinkIdentity(), replacement = LinkAddressPublisher()
        let reader = try replacement.reader
        let lookup = try HubAddressLookup(directory: directory, transport: Service(nil))
        lookup.install(try LinkAddressPublisher().reader, for: hub.publicKey)
        _ = await lookup.hints(for: hub.publicKey)
        XCTAssertTrue(lookup.missed)

        let listen = QUICListener.listen(certificates: directory.appendingPathComponent("Certificates"))
        let listener = try listen(hub, 0, { _ in true }) { _, data in
            if case .success(.addressReader) = LinkProtocol.decode(data) {
                return .response(LinkProtocol.encode(LinkResponse.addressReader(reader)))
            }
            var status = LinkStatus(hubName: "Studio", userName: "Ada", planName: "", harnesses: [], endpoints: [])
            status.addressLookup = true
            return .response(LinkProtocol.encode(LinkResponse.status(status)))
        }
        try listener.bind(to: "127.0.0.1")
        try await listener.start()
        defer { listener.stop() }
        let direct = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let saved = HubPairing.Hub(name: "Studio", key: hub.publicKey, endpoints: [], userName: "Ada", deviceEndpoints: [direct])
        try JSONEncoder().encode(saved).write(to: directory.appendingPathComponent("hub.json"))
        let phone = try HubPairing(directory: directory, deviceName: "Phone", addressTransport: Service(nil))
        await phone.refresh()
        XCTAssertNil(phone.error)
        let newAddress = LinkEndpoint(host: "192.0.2.2", port: 45000)
        let record = try replacement.publish([newAddress], issued: Int64(Date().timeIntervalSince1970 * 1000), hub: hub)
        let recovered = try HubAddressLookup(directory: directory, transport: Service(record))
        XCTAssertFalse(recovered.missed)
        let hints = await recovered.hints(for: hub.publicKey)
        XCTAssertEqual(hints, [newAddress])
    }
    #endif

    func testOldAndNewStatusDecodeAndNoReaderTravelsInStatus() throws {
        struct PreviousStatus: Codable { let hubName: String }
        var status = LinkStatus(hubName: "Studio", userName: "Ada", planName: "", harnesses: [], endpoints: [])
        let old = try LinkProtocol.encoder.encode(status)
        XCTAssertNil(try LinkProtocol.decoder.decode(LinkStatus.self, from: old).addressLookup)
        status.addressLookup = true
        let fresh = try LinkProtocol.encoder.encode(status)
        XCTAssertEqual(try LinkProtocol.decoder.decode(PreviousStatus.self, from: fresh).hubName, "Studio")
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: fresh) as? [String: Any])
        XCTAssertEqual(keys["addressLookup"] as? Bool, true)
        XCTAssertNil(keys["addressReader"])
    }
}
