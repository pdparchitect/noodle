// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import HubWire
import XCTest

/// Addresses a device keeps for a Hub on its own computer, which the Hub never puts in its invitations or status:
/// kept across joining and checking in, tried along with the Hub's, and trusted no more than any other address.
@MainActor final class HubPairingDeviceEndpointsTests: XCTestCase {
    /// A Hub saved before devices kept addresses of their own still loads, with none.
    func testAHubSavedWithoutLocalAddressesLoads() throws {
        let key = LinkIdentity().publicKey
        let old = HubPairing.Hub(name: "Studio", key: key, endpoints: [LinkEndpoint(host: "192.0.2.1", port: 1)], userName: "Ada")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json["deviceEndpoints"] = nil
        let loaded = try JSONDecoder().decode(HubPairing.Hub.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(loaded, old)
        XCTAssertEqual(loaded.deviceEndpoints, [])
    }

    func testReportUsesOnlyLabelsAndKeepsAWindowOfAttempts() {
        let history = HubRouteHistory()
        let a = LinkEndpoint(host: "home.local\nprivate", port: 43210)
        let b = LinkEndpoint(host: "2001:db8::1", port: 43211)
        for _ in 0..<64 { history.begin(a, .handshake).finish(.connected) }
        history.begin(b, .handshake).finish(.unanswered)
        history.begin(a, .reply).finish(.answered)
        XCTAssertEqual(history.attempts.count, 64)
        let report = history.report()
        XCTAssertTrue(report.contains("Address 2 handshake unanswered"))
        XCTAssertTrue(report.contains("Address 1 reply answered"))
        for secret in [a.host, b.host, "private", "43210", "43211"] { XCTAssertFalse(report.contains(secret)) }
        let late = history.begin(a, .reply)
        history.clear()
        late.finish(.answered)
        XCTAssertTrue(history.attempts.isEmpty)
    }

    #if os(Linux) || os(Windows)
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// A Hub reachable only on this computer's loopback, which tells devices of an address that answers nothing.
    private func listen(as hub: LinkIdentity) async throws -> LinkEndpoint {
        let elsewhere = [LinkEndpoint(host: "192.0.2.1", port: 9)]
        let listener = try QUICListener.listen(certificates: folder.appendingPathComponent("Certificates"))(hub, 0, { _ in true }) { _, data in
            guard case .success(let request) = LinkProtocol.decode(data) else { return .response(LinkProtocol.encode(LinkResponse.failure("?"))) }
            switch request {
            case .enroll, .status:
                return .response(LinkProtocol.encode(LinkResponse.status(LinkStatus(
                    hubName: "Studio", userName: "Ada", planName: "Default", harnesses: [], endpoints: elsewhere))))
            default:
                return .response(LinkProtocol.encode(LinkResponse.done))
            }
        }
        try await listener.start()
        addTeardownBlock { listener.stop() }
        return LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
    }

    private func invitation(to hub: LinkIdentity, endpoints: [LinkEndpoint] = [LinkEndpoint(host: "192.0.2.1", port: 9)]) -> String {
        LinkInvitation(hubName: "Studio", hubKey: hub.publicKey, endpoints: endpoints, userName: "Ada",
                       joinKey: LinkIdentity().privateKey.rawRepresentation, expires: Date().addingTimeInterval(600)).url().absoluteString
    }

    func testOnlyRecentAnswersOnThisKindOfNetworkGetAHeadStart() {
        let history = HubRouteHistory()
        let a = LinkEndpoint(host: "home.local", port: 123)
        history.setNetwork(.wifi)
        history.begin(a, .handshake).finish(.connected)
        XCTAssertNil(history.preferred(in: [a]))
        history.begin(a, .reply).finish(.answered)
        XCTAssertEqual(history.preferred(in: [a]), a)
        XCTAssertNil(history.preferred(in: []))
        history.setNetwork(.cellular)
        XCTAssertNil(history.preferred(in: [a]))
        XCTAssertEqual(history.lastSuccesses[a]?.network, .wifi)
        XCTAssertNotNil(history.lastSuccesses[a]?.elapsed)
    }

    private actor Counts {
        var writes = 0
        var alternatives = 0
        func record(write: Bool, alternative: Bool) {
            if write { writes += 1 }
            if alternative { alternatives += 1 }
        }
    }

    /// Both listeners have the same Hub key. Only the first is known until a check-in
    /// on the device identity, so it deterministically holds the shared connection.
    private func handoff(foreground: Bool, accepted: Bool, delay: Duration) async throws {
        let hub = LinkIdentity()
        let counts = Counts()
        func route(alternate: LinkEndpoint?) async throws -> LinkEndpoint {
            let serve = QUICListener.listen(certificates: folder.appendingPathComponent(UUID().uuidString))
            let listener = try serve(hub, 0, { _ in true }) { _, data in
                guard case .success(let request) = LinkProtocol.decode(data) else { return .response(Data()) }
                let endpoints: [LinkEndpoint]
                switch request {
                case .enroll: endpoints = []
                case .status:
                    await counts.record(write: false, alternative: alternate == nil)
                    if alternate == nil && !accepted { return .response(LinkProtocol.encode(LinkResponse.failure("Unavailable"))) }
                    endpoints = [alternate].compactMap { $0 }
                default:
                    await counts.record(write: true, alternative: alternate == nil)
                    try? await Task.sleep(for: delay)
                    return .response(LinkProtocol.encode(LinkResponse.done))
                }
                return .response(LinkProtocol.encode(LinkResponse.status(LinkStatus(
                    hubName: "Studio", userName: "Ada", planName: "Default", harnesses: [], endpoints: endpoints))))
            }
            try await listener.start()
            addTeardownBlock { listener.stop() }
            return LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        }
        let other = try await route(alternate: nil)
        let first = try await route(alternate: other)
        let pairing = HubPairing(directory: folder.appendingPathComponent("Client"), deviceName: "Laptop")
        await pairing.join(invitation(to: hub, endpoints: []), deviceEndpoints: [first])
        await pairing.refresh()
        XCTAssertEqual(pairing.endpoint, first)
        pairing.setForeground(foreground)
        pairing.slowAnswer = .milliseconds(100)
        let sending = Task { try await pairing.request(.markRead(LinkReadMark(conversationID: UUID(), messageID: UUID()))) }
        let check = foreground && delay > .zero
        if check && accepted {
            let end = ContinuousClock.now + .seconds(2)
            while pairing.endpoint != other && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(pairing.endpoint, other)
        }
        guard case .done = try await sending.value else { return XCTFail("original stream lost its reply") }
        try await Task.sleep(for: .milliseconds(140))
        let writes = await counts.writes
        let alternatives = await counts.alternatives
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(alternatives, check ? 1 : 0)
        XCTAssertEqual(pairing.endpoint, check && accepted ? other : first)
        XCTAssertEqual(LinkSessions.current(device: try pairing.identity().publicKey, hub: hub.publicKey), pairing.endpoint)
        XCTAssertNil(pairing.error)
    }

    func testSlowReplyMovesOverAndOriginalWriteFinishesOnce() async throws {
        try await handoff(foreground: true, accepted: true, delay: .seconds(1))
    }

    func testRejectedAlternateKeepsOriginalRoute() async throws {
        try await handoff(foreground: true, accepted: false, delay: .seconds(1))
    }

    func testBackgroundNeverChecksAlternates() async throws {
        try await handoff(foreground: false, accepted: true, delay: .milliseconds(400))
    }

    func testHealthyClientNeverChecksAlternates() async throws {
        try await handoff(foreground: true, accepted: true, delay: .zero)
    }

    func testSlowHubDoesNotHoldUpTheNextCheckIn() async throws {
        let hubs = HubMemberships(directory: folder.appendingPathComponent("Pairings"), deviceName: "Phone")
        for slow in [true, false] {
            let id = LinkIdentity()
            let listener = try QUICListener.listen(certificates: folder.appendingPathComponent(UUID().uuidString))(id, 0, { _ in true }) { _, data in
                let checking: Bool
                if case .success(.status) = LinkProtocol.decode(data) { checking = true } else { checking = false }
                if slow && checking { try? await Task.sleep(for: .seconds(2)) }
                return .response(LinkProtocol.encode(LinkResponse.status(LinkStatus(
                    hubName: checking ? "Updated" : "Initial", userName: "Test", planName: "Default", harnesses: [], endpoints: []))))
            }
            try await listener.start()
            addTeardownBlock { listener.stop() }
            let endpoint = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
            await hubs.join(invitation(to: id, endpoints: []), deviceEndpoints: [endpoint])
            XCTAssertNil(hubs.joinError)
        }
        let check = Task { await hubs.refreshAll() }
        let end = ContinuousClock.now + .seconds(5)
        while hubs.hubs.allSatisfy({ $0.status?.hubName == "Initial" }), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(hubs.hubs.map { $0.status?.hubName }, ["Initial", "Updated"])
        await check.value
        XCTAssertEqual(hubs.hubs.map { $0.status?.hubName }, ["Updated", "Updated"])
    }

    func testALocalAddressIsKeptAcrossJoiningAndCheckingInAndTriedFirst() async throws {
        let hub = LinkIdentity()
        let loopback = try await listen(as: hub)
        let device = folder.appendingPathComponent("Device")
        let pairing = HubPairing(directory: device, deviceName: "Laptop")

        await pairing.join(invitation(to: hub), deviceEndpoints: [loopback])

        XCTAssertNil(pairing.error)
        XCTAssertTrue(pairing.routeHistory.attempts.contains { $0.endpoint == loopback && $0.result == .answered })
        XCTAssertTrue(pairing.routeHistory.attempts.contains { $0.endpoint == loopback && $0.result == .connected })
        XCTAssertFalse(pairing.routeHistory.report().contains(loopback.host))
        XCTAssertEqual(pairing.endpoint, loopback)
        XCTAssertEqual(pairing.hub?.endpoints, [LinkEndpoint(host: "192.0.2.1", port: 9)], "the Hub's own addresses as it said")
        XCTAssertEqual(pairing.hub?.deviceEndpoints, [loopback])
        XCTAssertEqual(pairing.hub?.reachableEndpoints.first, loopback)

        await pairing.refresh()
        XCTAssertNil(pairing.error)
        XCTAssertEqual(pairing.hub?.deviceEndpoints, [loopback])
        guard case .done = try await pairing.request(.markRead(LinkReadMark(conversationID: UUID(), messageID: UUID()))) else {
            return XCTFail("not answered")
        }
        XCTAssertEqual(pairing.endpoint, loopback)

        // Kept between launches too.
        let again = HubPairing(directory: device, deviceName: "Laptop")
        XCTAssertEqual(again.hub?.deviceEndpoints, [loopback])
        await again.refresh()
        XCTAssertNil(again.error)
        XCTAssertEqual(again.endpoint, loopback)
    }

    /// A local address is no reason to trust what answers there: another Hub at it is refused.
    func testAnotherHubAtTheLocalAddressIsRefused() async throws {
        let impostor = try await listen(as: LinkIdentity())
        let pairing = HubPairing(directory: folder.appendingPathComponent("Device"), deviceName: "Laptop")

        await pairing.join(invitation(to: LinkIdentity(), endpoints: []), deviceEndpoints: [impostor])

        XCTAssertNotNil(pairing.error)
        XCTAssertNil(pairing.hub)
        XCTAssertEqual(pairing.routeHistory.attempts.first?.endpoint, impostor)
        XCTAssertFalse(pairing.routeHistory.attempts.contains { $0.result == .connected })
    }

    /// Addresses set for a Hub already joined are kept and used from then on.
    func testLocalAddressesCanBeSetAfterJoining() async throws {
        let hub = LinkIdentity()
        let loopback = try await listen(as: hub)
        let pairing = HubPairing(directory: folder.appendingPathComponent("Device"), deviceName: "Laptop")
        await pairing.join(invitation(to: hub), deviceEndpoints: [loopback])
        try pairing.setDeviceEndpoints([])
        XCTAssertEqual(pairing.hub?.deviceEndpoints, [])

        try pairing.setDeviceEndpoints([loopback])

        XCTAssertEqual(HubPairing(directory: pairing.directory, deviceName: "Laptop").hub?.deviceEndpoints, [loopback])
        await pairing.refresh()
        XCTAssertNil(pairing.error)
        XCTAssertEqual(pairing.endpoint, loopback)
    }
    #endif
}
