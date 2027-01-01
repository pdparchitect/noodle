// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import HubWire
import XCTest
#if os(Linux)
import Glibc
#endif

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

    func testActiveAddressesIgnoreOtherInterfacesAndIPv6PrivacyRotation() {
        func path(_ addresses: [String], other: String = "192.0.2.1", gateway: String = "a") -> HubNetworkChanges {
            let live = addresses.map { LinkInterfaceAddress(interface: "wifi", address: $0) }
            let unused = LinkInterfaceAddress(interface: "wired", address: other)
            return HubNetworkChanges(interfaces: live + [unused], routes: [gateway], activeInterfaces: ["wifi"])
        }
        let initial = path(["2001:db8::1", "2001:db8::2"])
        XCTAssertFalse(path(["2001:db8::1"], other: "192.0.2.2").changed(since: initial))
        XCTAssertFalse(path(["2001:db8::1", "2001:db8::3"]).changed(since: initial))
        XCTAssertTrue(path(["2001:db8::3"]).changed(since: initial))
        XCTAssertTrue(path(["2001:db8::1"], gateway: "b").changed(since: initial))
        XCTAssertTrue(path(["192.0.2.4"]).changed(since: path(["192.0.2.3"])))
    }

    func testPathChangeReopensLiveEventsAndLeavesAnOpenChannelAlone() async throws {
        let hub = LinkIdentity()
        let certificates = folder.appendingPathComponent("Certificates")
        let listener = try QUICListener.listen(certificates: certificates)(hub, 0, { _ in true }) { _, data in
            if data == Data("channel".utf8) {
                return .stream { stream in stream.onFrame { stream.send($0) } }
            }
            if case .success(.subscribe) = LinkProtocol.decode(data) {
                return .stream { stream in stream.send(LinkProtocol.encode(LinkEvent.botsChanged)) }
            }
            return .response(LinkProtocol.encode(LinkResponse.status(LinkStatus(
                hubName: "Studio", userName: "Ada", planName: "Default", harnesses: [], endpoints: []))))
        }
        try await listener.start()
        defer { listener.stop() }
        let route = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let pairing = HubPairing(directory: folder.appendingPathComponent("Client"), deviceName: "Laptop")
        await pairing.join(invitation(to: hub, endpoints: []), deviceEndpoints: [route])
        var received = 0
        let events = Task {
            await pairing.follow(pause: { _ in XCTFail("unnecessary backoff") }) {
                do {
                    for try await event in try await pairing.subscribe() {
                        if case .botsChanged = event { received += 1 }
                    }
                    return true
                } catch {
                    if !Task.isCancelled { XCTFail(error.localizedDescription) }
                    return false
                }
            }
        }
        defer { events.cancel() }
        func waitForEvents(_ number: Int) async throws {
            let end = ContinuousClock.now + .seconds(4)
            while received < number && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(received, number)
        }
        try await waitForEvents(1)
        let channel = try await LinkClient.channel(Data("channel".utf8), identity: pairing.identity(),
                                                   hubKey: hub.publicKey, endpoints: [route])
        defer { channel.cancel() }
        var frames = channel.frames.makeAsyncIterator()
        channel.send(Data([1]))
        let before = try await frames.next()
        XCTAssertEqual(before, Data([1]))
        let history = pairing.routeHistory
        let handshakes = history.attempts.filter { $0.stage == .handshake }.count
        let replies = history.attempts.filter { $0.result == .answered }.count
        pairing.resume()
        pairing.resume()
        let end = ContinuousClock.now + .seconds(2)
        while history.attempts.filter({ $0.result == .answered }).count == replies && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(history.attempts.filter { $0.result == .answered }.count, replies + 1)
        pairing.pathChanged()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(history.attempts.filter { $0.stage == .handshake }.count, handshakes)
        XCTAssertEqual(received, 1)
        pairing.networkChanged()
        try await waitForEvents(2)
        channel.send(Data([2]))
        let after = try await frames.next()
        XCTAssertEqual(after, Data([2]))
        events.cancel()
        await events.value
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

    #if os(Linux)
    /// An open UDP port with no reader keeps QUIC in its handshake until the path changes.
    private func changePath(during request: LinkRequest, written: Bool = false) async throws {
        let socket = Glibc.socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
        XCTAssertGreaterThanOrEqual(socket, 0)
        defer { _ = Glibc.close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                XCTAssertEqual(Glibc.bind(socket, $0, length), 0)
                XCTAssertEqual(getsockname(socket, $0, &length), 0)
            }
        }
        let silent = LinkEndpoint(host: "127.0.0.1", port: UInt16(bigEndian: address.sin_port))
        let counts = Counts()
        let hub = LinkIdentity()
        let serve = QUICListener.listen(certificates: folder.appendingPathComponent("Certificates"))
        let listener = try serve(hub, 0, { _ in true }) { _, data in
            guard case .success(let received) = LinkProtocol.decode(data) else { return .response(Data()) }
            switch received {
            case .enroll, .status:
                return .response(LinkProtocol.encode(LinkResponse.status(LinkStatus(
                    hubName: "Studio", userName: "Ada", planName: "Default", harnesses: [], endpoints: [silent]))))
            default: break
            }
            await counts.record(write: true, alternative: false)
            if written { try? await Task.sleep(for: .milliseconds(300)) }
            switch received {
            case .markRead, .signIn: return .response(LinkProtocol.encode(LinkResponse.done))
            default: return .stream { stream in stream.send(LinkProtocol.encode(LinkEvent.botsChanged)) }
            }
        }
        try await listener.start()
        defer { listener.stop() }
        let real = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let pairing = HubPairing(directory: folder.appendingPathComponent("Client"), deviceName: "Laptop")
        await pairing.join(invitation(to: hub, endpoints: [real]), deviceEndpoints: written ? [real] : [])
        let operation = Task {
            switch request {
            case .markRead:
                guard case .done = try await pairing.request(request) else { return XCTFail("lost request") }
            case .signIn(let id, let redirect):
                try await pairing.signIn(connectionID: id, redirect: redirect)
            case .subscribe:
                let events = try await pairing.subscribe()
                var iterator = events.makeAsyncIterator()
                let event = try await iterator.next()
                XCTAssertEqual(event, .botsChanged)
            default:
                let channel = try await pairing.channel(request)
                defer { channel.cancel() }
                var iterator = channel.frames.makeAsyncIterator()
                let frame = try await iterator.next()
                XCTAssertEqual(frame, LinkProtocol.encode(LinkEvent.botsChanged))
            }
        }
        defer { operation.cancel() }
        let end = ContinuousClock.now + .seconds(4)
        if written {
            while await counts.writes == 0 && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
            let delivered = await counts.writes
            XCTAssertEqual(delivered, 1)
            pairing.networkChanged()
        } else {
            while pairing.routeHistory.attempts.last?.endpoint != silent && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(pairing.routeHistory.attempts.last?.result, .waiting)
            try pairing.setDeviceEndpoints([real])
        }
        try await operation.value
        XCTAssertLessThan(ContinuousClock.now, end)
        let writes = await counts.writes
        XCTAssertEqual(writes, 1)
    }

    func testUnwrittenRequestConnectsAgainOnTheNewPath() async throws {
        try await changePath(during: .markRead(LinkReadMark(conversationID: UUID(), messageID: UUID())))
    }

    func testUnwrittenLiveViewOpensOnNewPath() async throws {
        try await changePath(during: .openSurface(conversationID: UUID(), attachmentID: UUID()))
    }

    func testUnwrittenSharedChannelOpensOnNewPath() async throws {
        try await changePath(during: .openComputerTerminal(LinkComputerTerminal(computerID: UUID(), columns: 80, rows: 24)))
    }

    func testUnwrittenSignInOpensOnNewPath() async throws {
        let callback = try XCTUnwrap(URL(string: "noodle://callback"))
        try await changePath(during: .signIn(connectionID: UUID(), redirect: callback))
    }

    func testUnwrittenSubscriptionOpensOnNewPath() async throws {
        try await changePath(during: .subscribe)
    }

    func testLiveViewAlreadyWrittenContinuesOnce() async throws {
        try await changePath(during: .openSurface(conversationID: UUID(), attachmentID: UUID()), written: true)
    }

    func testSubscriptionAlreadyWrittenContinuesOnce() async throws {
        try await changePath(during: .subscribe, written: true)
    }
    #endif

    func testChangingPathsAfterTheWriteDoesNotSendItAgain() async throws {
        let counts = Counts()
        let hub = LinkIdentity()
        let serve = QUICListener.listen(certificates: folder.appendingPathComponent("Certificates"))
        let listener = try serve(hub, 0, { _ in true }) { _, data in
            if case .success(.markRead) = LinkProtocol.decode(data) {
                await counts.record(write: true, alternative: false)
                try? await Task.sleep(for: .milliseconds(500))
                return .response(LinkProtocol.encode(LinkResponse.done))
            }
            return .response(LinkProtocol.encode(LinkResponse.status(LinkStatus(
                hubName: "Studio", userName: "Ada", planName: "Default", harnesses: [], endpoints: []))))
        }
        try await listener.start()
        defer { listener.stop() }
        let real = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let pairing = HubPairing(directory: folder.appendingPathComponent("Client"), deviceName: "Laptop")
        await pairing.join(invitation(to: hub, endpoints: []), deviceEndpoints: [real])
        let write = Task { try await pairing.request(.markRead(LinkReadMark(conversationID: UUID(), messageID: UUID()))) }
        let end = ContinuousClock.now + .seconds(3)
        while await counts.writes == 0 && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        pairing.networkChanged()
        guard case .done = try await write.value else { return XCTFail("the original request was lost") }
        let writes = await counts.writes
        XCTAssertEqual(writes, 1)
    }

    func testResumeReplacesASilentConnectionAfterOneSecond() async throws {
        let counts = Counts()
        let hub = LinkIdentity()
        let serve = QUICListener.listen(certificates: folder.appendingPathComponent("Certificates"))
        let listener = try serve(hub, 0, { _ in true }) { _, data in
            if case .success(.status) = LinkProtocol.decode(data) {
                await counts.record(write: true, alternative: false)
                if await counts.writes == 2 { try? await Task.sleep(for: .seconds(4)) }
            }
            return .response(LinkProtocol.encode(LinkResponse.status(LinkStatus(
                hubName: "Studio", userName: "Ada", planName: "Default", harnesses: [], endpoints: []))))
        }
        try await listener.start()
        defer { listener.stop() }
        let real = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let pairing = HubPairing(directory: folder.appendingPathComponent("Client"), deviceName: "Laptop")
        await pairing.join(invitation(to: hub, endpoints: []), deviceEndpoints: [real])
        await pairing.refresh()
        let start = ContinuousClock.now
        pairing.resume()
        while await counts.writes < 3 && ContinuousClock.now - start < .seconds(3) { try await Task.sleep(for: .milliseconds(20)) }
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(900))
        XCTAssertLessThan(elapsed, .seconds(3))
        let requests = await counts.writes
        XCTAssertEqual(requests, 3)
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
    private func handoff(foreground: Bool, accepted: Bool, delay: Duration, responsive: Bool = false) async throws {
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
                    if alternate != nil && !responsive, await counts.writes > 0 {
                        try? await Task.sleep(for: .seconds(2))
                    }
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
        if check && accepted && !responsive {
            let end = ContinuousClock.now + .seconds(3)
            while pairing.endpoint != other && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(pairing.endpoint, other)
        }
        guard case .done = try await sending.value else { return XCTFail("original stream lost its reply") }
        try await Task.sleep(for: .milliseconds(140))
        let writes = await counts.writes
        let alternatives = await counts.alternatives
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(alternatives, check ? 1 : 0)
        XCTAssertEqual(pairing.endpoint, check && accepted && !responsive ? other : first)
        XCTAssertEqual(LinkSessions.current(device: try pairing.identity().publicKey, hub: hub.publicKey), pairing.endpoint)
        XCTAssertNil(pairing.error)
    }

    func testSlowReplyMovesOverAndOriginalWriteFinishesOnce() async throws {
        try await handoff(foreground: true, accepted: true, delay: .seconds(2))
    }

    func testEightSecondOperationOnResponsiveHubKeepsTheRoute() async throws {
        try await handoff(foreground: true, accepted: true, delay: .seconds(8), responsive: true)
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
