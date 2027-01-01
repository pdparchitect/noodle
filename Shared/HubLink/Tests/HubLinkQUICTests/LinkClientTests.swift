// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(Windows)
import Foundation
@testable import HubLink
import HubWire
import SurfaceWire
import XCTest

/// A device's link to its Hub on Linux, against the Hub's own listener there: the Hub is pinned by
/// key, requests are answered, pushed frames and channels work, and a Hub gone quiet is noticed.
final class LinkClientTests: XCTestCase {
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [Data] = []
        func record(_ request: Data) { lock.withLock { requests.append(request) } }
        var all: [Data] { lock.withLock { requests } }
    }

    private let hub = LinkIdentity()
    private let device = LinkIdentity()
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// The Hub, letting in only this test's device.
    private func listen(_ handler: @escaping @Sendable (LinkPublicKey, Data) async -> LinkReply) async throws -> LinkEndpoint {
        let device = device.publicKey
        let listener = try QUICListener.listen(certificates: folder)(hub, 0, { $0 == device }, handler)
        try await listener.start()
        addTeardownBlock { listener.stop() }
        return LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
    }

    private func exchange(_ request: Data, endpoints: [LinkEndpoint], hubKey: LinkPublicKey? = nil,
                          timeout: Duration = .seconds(5)) async throws -> (response: Data, endpoint: LinkEndpoint) {
        try await LinkClient.exchange(request, identity: device, hubKey: hubKey ?? hub.publicKey, endpoints: endpoints, timeout: timeout)
    }

    func testCertificateChoiceHonorsTheOlderApplicationInEitherRole() async throws {
        for legacyClient in [true, false] {
            let client = legacyClient ? LinkIdentity(postQuantumPrivateKey: nil) : LinkIdentity()
            let server = legacyClient ? LinkIdentity() : LinkIdentity(postQuantumPrivateKey: nil)
            let listener = try QUICListener.listen(certificates: folder)(server, 0, { $0 == client.publicKey },
                                                                        { _, bytes in .response(bytes) })
            try await listener.start()
            defer { listener.stop() }
            let reply = try await LinkClient.exchange(Data([7]), identity: client, hubKey: server.publicKey,
                endpoints: [LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))])
            XCTAssertEqual(reply.response, Data([7]))
            // A legacy application can parse only a classical leaf even on a PQ-capable TLS stack.
            XCTAssertTrue(client.peerTrust.allows(server.publicKey, postQuantumKey: nil))
            XCTAssertTrue(server.peerTrust.allows(client.publicKey, postQuantumKey: nil))
        }
    }

    func testBothPeersPinTheTLSAuthenticationKeyAfterAnExchange() async throws {
        let endpoint = try await listen { _, request in .response(request) }
        let reply = try await exchange(Data("paired".utf8), endpoints: [endpoint])
        XCTAssertEqual(reply.response, Data("paired".utf8))
        XCTAssertFalse(device.peerTrust.allows(hub.publicKey, postQuantumKey: nil))
        XCTAssertFalse(hub.peerTrust.allows(device.publicKey, postQuantumKey: nil))
        XCTAssertTrue(device.peerTrust.allows(hub.publicKey, postQuantumKey: hub.postQuantumPrivateKey?.publicKey.rawRepresentation))
        XCTAssertTrue(hub.peerTrust.allows(device.publicKey, postQuantumKey: device.postQuantumPrivateKey?.publicKey.rawRepresentation))
    }

    func testLegacyHubCanUpgradeButCannotRevertOrReplaceItsPinnedKey() async throws {
        let asked = Asked()
        func endpoint(for identity: LinkIdentity) async throws -> LinkEndpoint {
            let listener = try QUICListener.listen(certificates: folder.appendingPathComponent(UUID().uuidString))(
                identity, 0, { _ in true }, { _, bytes in asked.record(bytes); return .response(bytes) })
            try await listener.start()
            addTeardownBlock { listener.stop() }
            return LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        }
        let legacy = try await endpoint(for: LinkIdentity(privateKey: hub.privateKey, postQuantumPrivateKey: nil))
        let modern = try await endpoint(for: hub)
        let replacement = try await endpoint(for: LinkIdentity(privateKey: hub.privateKey))
        let first = try await exchange(Data([1]), endpoints: [legacy])
        XCTAssertEqual(first.response, Data([1]))
        LinkClient.dropConnection(identity: device, hubKey: hub.publicKey)
        let upgraded = try await exchange(Data([2]), endpoints: [modern])
        XCTAssertEqual(upgraded.response, Data([2]))
        LinkClient.dropConnection(identity: device, hubKey: hub.publicKey)
        for rejected in [legacy, replacement] {
            do {
                _ = try await exchange(Data([3]), endpoints: [rejected])
                XCTFail("A pinned Hub changed its authentication key")
            } catch is LinkError {}
        }
        XCTAssertEqual(asked.all, [Data([1]), Data([2])])
    }

    func testHubRejectsClassicalAndReplacementDeviceKeysAfterUpgrade() async throws {
        let asked = Asked()
        let endpoint = try await listen { _, bytes in asked.record(bytes); return .response(bytes) }
        let legacy = LinkIdentity(privateKey: device.privateKey, postQuantumPrivateKey: nil)
        func send(_ byte: UInt8, as identity: LinkIdentity) async throws {
            LinkClient.dropConnection(identity: identity, hubKey: hub.publicKey)
            _ = try await LinkClient.exchange(Data([byte]), identity: identity, hubKey: hub.publicKey,
                                              endpoints: [endpoint], timeout: .seconds(5))
        }
        try await send(1, as: legacy)
        try await send(2, as: device)
        for rejected in [legacy, LinkIdentity(privateKey: device.privateKey)] {
            do {
                try await send(3, as: rejected)
                XCTFail("A device changed its pinned authentication key")
            } catch {}
        }
        XCTAssertEqual(asked.all, [Data([1]), Data([2])])
    }

    func testCachedLegacyConnectionCannotBypassANewerPin() async throws {
        let legacyHub = LinkIdentity(privateKey: hub.privateKey, postQuantumPrivateKey: nil)
        let asked = Asked()
        let listener = try QUICListener.listen(certificates: folder)(legacyHub, 0, { _ in true }, { _, bytes in
            asked.record(bytes)
            return .response(bytes)
        })
        try await listener.start()
        addTeardownBlock { listener.stop() }
        let endpoint = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        _ = try await exchange(Data([1]), endpoints: [endpoint])
        // A second process or a dedicated connection authenticated the upgraded Hub.
        try device.peerTrust.commit(hub.publicKey, postQuantumKey: hub.postQuantumPrivateKey?.publicKey.rawRepresentation)
        do {
            _ = try await exchange(Data([2]), endpoints: [endpoint])
            XCTFail("The cached classical connection bypassed the pin")
        } catch is LinkError {}
        XCTAssertEqual(asked.all, [Data([1])])
    }

    func testNetworkChangeSeesSameInterfaceRenumberingAndGatewayButIgnoresOrder() {
        let a = LinkInterfaceAddress(interface: "wifi", address: "192.0.2.1")
        let b = LinkInterfaceAddress(interface: "wifi", address: "192.0.2.2")
        let initial = HubNetworkChanges(interfaces: [a, b], routes: ["wifi", "gw"])
        XCTAssertEqual(initial, HubNetworkChanges(interfaces: [b, a], routes: ["gw", "wifi"]))
        XCTAssertNotEqual(initial, HubNetworkChanges(interfaces: [b], routes: ["wifi", "gw"]))
        XCTAssertNotEqual(initial, HubNetworkChanges(interfaces: [a, b], routes: ["wifi", "other"]))
    }

    func testACachedConnectionIsNotUsedAfterItsEndpointWasRemoved() async throws {
        let old = try await listen { _, _ in .response(Data([1])) }
        let current = try await listen { _, _ in .response(Data([2])) }
        let first = try await exchange(Data([0]), endpoints: [old])
        XCTAssertEqual(first.response, Data([1]))
        let next = try await exchange(Data([0]), endpoints: [current])
        XCTAssertEqual(next.endpoint, current)
        XCTAssertEqual(next.response, Data([2]))
    }

    func testARequestIsAnsweredByThePinnedHub() async throws {
        let hub = try await listen { key, request in .response(Data("\(key.x963.count):".utf8) + request) }
        let (response, endpoint) = try await exchange(Data("hello".utf8), endpoints: [hub])
        XCTAssertEqual(response, Data("65:hello".utf8))
        XCTAssertEqual(endpoint, hub)
    }

    /// Something else at the Hub's address, with another key, never hears the request.
    func testAnotherServerAtTheAddressIsNeverSentTheRequest() async throws {
        let asked = Asked()
        let hub = try await listen { _, request in
            asked.record(request)
            return .response(Data("no".utf8))
        }
        do {
            _ = try await exchange(Data("secret".utf8), endpoints: [hub], hubKey: LinkIdentity().publicKey)
            XCTFail("a server with another key was answered")
        } catch let error as LinkError {
            XCTAssertTrue(error.isUnreachable, error.message)
        }
        XCTAssertEqual(asked.all, [])
    }

    func testManyRequestsAtOnceAreEachAnswered() async throws {
        let hub = try await listen { _, request in .response(request + request) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                group.addTask {
                    let (response, _) = try await self.exchange(Data("r\(index)".utf8), endpoints: [hub])
                    XCTAssertEqual(response, Data("r\(index)r\(index)".utf8))
                }
            }
            try await group.waitForAll()
        }
        // A fresh connection after dropping the one kept answers as well.
        LinkClient.dropConnection(identity: device, hubKey: self.hub.publicKey)
        let again = try await exchange(Data("again".utf8), endpoints: [hub])
        XCTAssertEqual(again.response, Data("againagain".utf8))
    }

    func testAnAddressThatDoesNotAnswerIsPassedOver() async throws {
        let hub = try await listen { _, _ in .response(Data("here".utf8)) }
        let nowhere = LinkEndpoint(host: "127.0.0.1", port: 9)
        let (response, endpoint) = try await exchange(Data("hi".utf8), endpoints: [nowhere, hub])
        XCTAssertEqual(response, Data("here".utf8))
        XCTAssertEqual(endpoint, hub)
    }

    func testAHubNoAddressReachesSaysSo() async throws {
        do {
            _ = try await exchange(Data("hi".utf8), endpoints: [LinkEndpoint(host: "127.0.0.1", port: 9)], timeout: .seconds(2))
            XCTFail("an answer came from nowhere")
        } catch let error as LinkError {
            XCTAssertTrue(error.isUnreachable, error.message)
        }
    }

    func testAnAnswerLargerThanAnyRequestArrivesWhole() async throws {
        let big = Data((0..<(5 << 20)).map { UInt8(truncatingIfNeeded: $0 * 7) })
        let hub = try await listen { _, _ in .response(big) }
        let answer = try await exchange(Data("big".utf8), endpoints: [hub])
        XCTAssertEqual(answer.response, big)
    }

    func testASubscriptionHearsWhatTheHubPushes() async throws {
        let hub = try await listen { _, _ in
            .stream { stream in
                stream.send(Data("a".utf8))
                stream.send(Data("bb".utf8))
                stream.close()
            }
        }
        let subscription = try await LinkClient.subscribe(Data("watch".utf8), identity: device, hubKey: self.hub.publicKey, endpoints: [hub])
        try await subscription.heard()
        var frames: [Data] = []
        for try await frame in subscription.frames { frames.append(frame) }
        XCTAssertEqual(frames, [Data("a".utf8), Data("bb".utf8)])
        XCTAssertEqual(subscription.endpoint, hub)
    }

    /// A Hub that will not open the stream says why, once.
    func testARefusedSubscriptionSaysWhy() async throws {
        let hub = try await listen { _, _ in .response(LinkProtocol.encode(LinkResponse.failure("Not for you."))) }
        let subscription = try await LinkClient.subscribe(Data("watch".utf8), identity: device, hubKey: self.hub.publicKey, endpoints: [hub])
        do {
            try await subscription.heard()
            XCTFail("a refusal was taken as the stream")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Not for you.")
        }
    }

    /// The Hub keeps a stream alive every ten seconds; a stream silent for longer has lost the Hub.
    func testASilentHubEndsTheSubscription() async throws {
        let hub = try await listen { _, _ in .stream { _ in } }
        let subscription = try await LinkClient.subscribe(Data("watch".utf8), identity: device, hubKey: self.hub.publicKey,
                                                          endpoints: [hub], silenceLimit: .seconds(1))
        do {
            for try await _ in subscription.frames {}
            XCTFail("the silent stream did not end")
        } catch let error as LinkError {
            XCTAssertTrue(error.isUnreachable)
            XCTAssertEqual(error.message, "The Hub stopped answering.")
        }
    }

    #if os(Linux)
    func testLivePasteBoundariesAndNextFrameOverQUIC() async throws {
        var fds = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds) == 0 else { return XCTFail("socketpair") }
        let companion = SurfaceSocket(fd: fds[0]), host = SurfaceSocket(fd: fds[1])
        defer { host.close(); companion.close() }
        let endpoint = try await listen { _, _ in .stream { LinkSurface.relay(companion, to: $0) } }
        let channel = try await LinkClient.channel(Data("live".utf8), identity: device, hubKey: hub.publicKey, endpoints: [endpoint])
        defer { channel.cancel() }
        let limit = SurfacePaste.maximumBytes
        let texts = ["a", "\"\n", "\u{1}"].map { String(repeating: $0, count: limit / $0.utf8.count) }
        let received = Asked()
        let reader = Task {
            for await frame in host.frames {
                switch SurfaceControl(frame) {
                case .input(.paste(let text))?:
                    received.record(Data(text.utf8))
                    host.send(SurfacePaste.accepted.encoded)
                case .input(.key(.enter))?:
                    host.send(SurfaceStatus(notice: .starting).encoded)
                default: break
                }
            }
        }
        defer { reader.cancel() }
        var replies = channel.frames.makeAsyncIterator()
        for text in texts {
            channel.send(LinkSurface.control(.input(.paste(text))))
            let frame = try await replies.next()
            XCTAssertEqual(frame.flatMap(LinkSurface.message), .paste(.accepted))
        }
        let oversize = texts[2] + "x"
        channel.send(LinkSurface.control(.input(.paste(oversize))))
        let refusal = try await replies.next()
        XCTAssertEqual(refusal.flatMap(LinkSurface.message), .paste(.failed(try XCTUnwrap(SurfacePaste.rejection(for: oversize)))))
        channel.send(LinkSurface.control(.input(.key(.enter))))
        let next = try await replies.next()
        XCTAssertEqual(next.flatMap(LinkSurface.message), .notice(.starting))
        XCTAssertEqual(received.all, texts.map { Data($0.utf8) })
    }
    #endif

    func testAChannelCarriesFramesBothWays() async throws {
        let hub = try await listen { _, request in
            .stream { stream in stream.onFrame { stream.send(request + Data(":".utf8) + $0) } }
        }
        let channel = try await LinkClient.channel(Data("ch".utf8), identity: device, hubKey: self.hub.publicKey, endpoints: [hub])
        channel.send(Data("x".utf8))
        channel.send(Data("y".utf8))
        var frames: [Data] = []
        for try await frame in channel.frames {
            frames.append(frame)
            if frames.count == 2 { break }
        }
        channel.cancel()
        XCTAssertEqual(frames, [Data("ch:x".utf8), Data("ch:y".utf8)])
    }
}
#endif
