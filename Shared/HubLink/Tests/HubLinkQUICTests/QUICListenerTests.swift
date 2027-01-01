// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(Windows)
import CNoodleQUIC
import Foundation
import HubWire
import SwiftASN1
@testable import HubLink
import XCTest

/// The Linux listener serves devices as Noodle Hub's does on a Mac: pinned keys at the handshake and on
/// every stream, a request per stream, pushed frames, and channels both ways.
final class QUICListenerTests: XCTestCase {
    private final class Admitted: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: Set<LinkPublicKey> = []
        func insert(_ key: LinkPublicKey) { lock.withLock { _ = keys.insert(key) } }
        func remove(_ key: LinkPublicKey) { lock.withLock { _ = keys.remove(key) } }
        func contains(_ key: LinkPublicKey) -> Bool { lock.withLock { keys.contains(key) } }
    }

    private let hub = LinkIdentity()
    private let device = LinkIdentity()
    private let admitted = Admitted()
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        admitted.insert(device.publicKey)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testUnwritableKeyStopsListenerCreation() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("link-key.pem"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try QUICListener.listen(certificates: folder)(hub, 0, { _ in false }) { _, _ in .response(Data()) })
    }

    private func listen(_ handler: @escaping @Sendable (LinkPublicKey, Data) async -> LinkReply) async throws -> any LinkListening {
        let admitted = admitted
        let listener = try QUICListener.listen(certificates: folder.appendingPathComponent("hub"))(hub, 0, { admitted.contains($0) }, handler)
        try await listener.start()
        addTeardownBlock { listener.stop() }
        return listener
    }

    private final class Peer: @unchecked Sendable { var certificate: [UInt8] = [] }

    /// Connects as `identity`, returning the client and the key the server's certificate carries.
    private func connect(to listener: any LinkListening, as identity: LinkIdentity? = nil) throws -> (OpaquePointer, LinkPublicKey?) {
        let pem = try LinkCertificate.pem(for: identity ?? device)
        let peer = Unmanaged.passRetained(Peer())
        defer { peer.release() }
        var answered: Int32 = 0, error = [CChar](repeating: 0, count: 256)
        guard let client = nq_connect("127.0.0.1", listener.port!, pem.certificate, pem.key, (identity ?? device).postQuantumPrivateKey == nil ? 0 : 1, { context, bytes, length in
            Unmanaged<Peer>.fromOpaque(context!).takeUnretainedValue().certificate = Array(UnsafeBufferPointer(start: bytes, count: length))
            return 1
        }, peer.toOpaque(), 5_000, &answered, &error, error.count) else {
            throw LinkError(String(cString: error))
        }
        addTeardownBlock { nq_client_close(client) }
        return (client, LinkCertificate.key(of: peer.takeUnretainedValue().certificate))
    }

    /// Nil when the connection is closed already, as it can be by the time a refused client opens one.
    private func open(_ client: OpaquePointer, _ bytes: Data, finish: Bool = true) -> OpaquePointer? {
        guard let stream = bytes.withUnsafeBytes({ nq_client_open(client, $0.baseAddress, $0.count, finish ? 1 : 0) }) else { return nil }
        addTeardownBlock { nq_stream_release(stream) }
        return stream
    }

    /// Everything until the server finishes; nil if the stream never opened, fails or goes quiet.
    private func readAll(_ stream: OpaquePointer?, timeout: Int32 = 5_000) -> Data? {
        guard let stream else { return nil }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = nq_client_read(stream, &buffer, buffer.count, timeout)
            if count == 0 { return data }
            if count < 0 { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    private func frame(_ payload: Data) -> Data {
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) } + payload
    }

    func testARequestIsAnsweredWithWhoAskedAndTheServerIsWhoItSays() async throws {
        let listener = try await listen { key, request in .response(Data("\(key.x963.count):".utf8) + request) }
        let (client, serverKey) = try connect(to: listener)
        XCTAssertEqual(serverKey, hub.publicKey)
        XCTAssertEqual(readAll(open(client, Data("hello".utf8))), Data("65:hello".utf8))
    }

    func testUpdatedPeersNegotiateHybridPostQuantumKeyExchange() async throws {
        let listener = try await listen { _, request in .response(request) }
        let (client, serverKey) = try connect(to: listener)
        XCTAssertEqual(serverKey, hub.publicKey)
        XCTAssertEqual(nq_client_tls_group(client), 4588, "Both updated peers must negotiate X25519MLKEM768")
        XCTAssertEqual(readAll(open(client, Data("hybrid".utf8))), Data("hybrid".utf8))
    }

    func testUpdatedPeersAuthenticateWithMLDSATLSCertificates() async throws {
        let listener = try await listen { _, request in .response(request) }
        let pem = try LinkCertificate.pem(for: device)
        let peer = Unmanaged.passRetained(Peer())
        defer { peer.release() }
        var answered: Int32 = 0, error = [CChar](repeating: 0, count: 256)
        let client = nq_connect("127.0.0.1", listener.port!, pem.certificate, pem.key, 1, { context, bytes, length in
            Unmanaged<Peer>.fromOpaque(context!).takeUnretainedValue().certificate = Array(UnsafeBufferPointer(start: bytes, count: length))
            return 1
        }, peer.toOpaque(), 5_000, &answered, &error, error.count)
        let connected = try XCTUnwrap(client, String(cString: error))
        defer { nq_client_close(connected) }
        let certificate = try DER.parse(peer.takeUnretainedValue().certificate)
        guard case .constructed(let fields) = certificate.content,
              case .constructed(let algorithm) = Array(fields)[1].content else { return XCTFail("Invalid certificate") }
        XCTAssertEqual(try ASN1ObjectIdentifier(derEncoded: Array(algorithm)[0]), [2, 16, 840, 1, 101, 3, 4, 3, 18])
        XCTAssertEqual(readAll(open(connected, Data("native TLS".utf8))), Data("native TLS".utf8))
    }

    func testManyRequestsShareOneConnection() async throws {
        let listener = try await listen { _, request in .response(request + request) }
        let (client, _) = try connect(to: listener)
        let streams = (0..<40).map { open(client, Data("r\($0)".utf8)) }
        for (index, stream) in streams.enumerated() {
            XCTAssertEqual(readAll(stream), Data("r\(index)r\(index)".utf8))
        }
    }

    func testAnAnswerLargerThanAnyRequestArrivesWhole() async throws {
        let big = Data((0..<(5 << 20)).map { UInt8(truncatingIfNeeded: $0 * 7) })
        let listener = try await listen { _, _ in .response(big) }
        let (client, _) = try connect(to: listener)
        XCTAssertEqual(readAll(open(client, Data("big".utf8)), timeout: 15_000), big)
    }

    /// TLS 1.3 lets a client count the handshake done before the server has checked its certificate,
    /// so a stranger may seem to connect; it is refused there, and nothing it sends reaches the Hub.
    func testAKeyTheHubDoesNotKnowIsRefusedAtTheHandshake() async throws {
        let asked = Admitted()
        let listener = try await listen { key, _ in
            asked.insert(key)
            return .response(Data("no".utf8))
        }
        let stranger = LinkIdentity()
        if let (client, _) = try? connect(to: listener, as: stranger) {
            XCTAssertNil(readAll(open(client, Data("hello".utf8)), timeout: 3_000))
        }
        XCTAssertFalse(asked.contains(stranger.publicKey))
    }

    func testAStreamPushesFramesUntilTheHubEndsIt() async throws {
        let listener = try await listen { _, _ in
            .stream { stream in
                stream.send(Data("a".utf8))
                stream.send(Data("bb".utf8))
                stream.close()
            }
        }
        let (client, _) = try connect(to: listener)
        XCTAssertEqual(readAll(open(client, Data("watch".utf8))), frame(Data("a".utf8)) + frame(Data("bb".utf8)))
    }

    /// A channel's request is a frame and the stream stays open both ways; frames sent with it, before
    /// anyone listens, are kept.
    func testAChannelCarriesFramesBothWays() async throws {
        let listener = try await listen { _, request in
            .stream { stream in stream.onFrame { stream.send(request + Data(":".utf8) + $0) } }
        }
        let (client, _) = try connect(to: listener)
        let channel = try XCTUnwrap(open(client, frame(Data("ch".utf8)) + frame(Data("x".utf8)), finish: false))
        var buffer = [UInt8](repeating: 0, count: 64)
        var received = Data()
        while received.count < 8 {
            let count = nq_client_read(channel, &buffer, buffer.count, 5_000)
            guard count > 0 else { return XCTFail("the channel's answer did not come") }
            received.append(contentsOf: buffer.prefix(count))
        }
        XCTAssertEqual(received, frame(Data("ch:x".utf8)))
    }

    /// A device removed while watching loses the stream; a new request on the same connection is refused.
    func testARemovedDeviceLosesWhatItHasOpen() async throws {
        let listener = try await listen { _, request in
            request == Data("watch".utf8) ? .stream { _ in } : .response(Data("ok".utf8))
        }
        let (client, _) = try connect(to: listener)
        let watching = open(client, Data("watch".utf8))
        try await Task.sleep(for: .milliseconds(300))
        admitted.remove(device.publicKey)
        listener.disconnectRefused()
        XCTAssertEqual(readAll(watching), Data())
        XCTAssertNil(readAll(open(client, Data("again".utf8))))
    }
}
#endif
