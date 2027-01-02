// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Network)
import Foundation
import HubWire
import Network
import Security

enum LinkQUIC {
    // Network.framework negotiates hybrid key exchange independently. The v2 protocol also
    // requires ML-DSA-65 TLS signatures, which the Apple handshake does not advertise.
    static let alpn = LinkLimits.alpn
    static let requestLimit = LinkLimits.request
    /// What a device reads from the Hub it pinned: answers and pushed frames, such as a bot list
    /// carrying photo avatars or a video key frame, can be far larger than any request.
    static let answerLimit = 64 << 20
    static let queue = DispatchQueue(label: "HubLink")
    /// Streams a device may open on one connection in its life: QUIC lets a peer open only as many
    /// as the other side allows, and Network.framework never raises what it allowed at first.
    static let streamLimit = 1 << 20

    /// Both sides present their key. `verify` decides whether the peer's key is acceptable.
    static func parameters(identity: LinkIdentity, verify: @escaping @Sendable (LinkPublicKey) -> Bool) throws -> NWParameters {
        let options = NWProtocolQUIC.Options(alpn: [alpn])
        options.idleTimeout = Int(LinkLimits.idleTimeout * 1000)
        options.initialMaxStreamsBidirectional = streamLimit
        let security = options.securityProtocolOptions
        sec_protocol_options_set_local_identity(security, try identity.secIdentity())
        sec_protocol_options_set_peer_authentication_required(security, true)
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv13)
        sec_protocol_options_set_verify_block(security, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            // The current Apple identity adapter presents P-256. Honor existing ML-DSA pins
            // when a pairing directory is moved between hosts.
            guard let certificate = chain?.first, let key = LinkPublicKey(certificate: certificate) else {
                return complete(false)
            }
            complete(verify(key) && identity.peerTrust.allows(key, postQuantumKey: nil))
        }, queue)
        return NWParameters(quic: options)
    }

    static func peerKey(of connection: NWConnection) -> LinkPublicKey? {
        guard let metadata = connection.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata else { return nil }
        var key: LinkPublicKey?
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            if key == nil { key = LinkPublicKey(certificate: sec_certificate_copy_ref(certificate).takeRetainedValue()) }
        }
        return key
    }

    /// Apple currently negotiates P-256. Check the caller's current trust store again before
    /// sending on a ready stream, including one opened on a connection kept from an earlier call.
    static func checkStream(_ connection: NWConnection, peer: LinkPublicKey, trust: LinkPeerTrust) throws {
        do { try trust.commit(peer, postQuantumKey: nil) }
        catch { connection.cancel(); throw error }
    }

    /// Reads a request: a channel sends it as one frame and keeps its side open, anything else
    /// sends it whole and finishes. A frame starts with a zero byte, a JSON request with "{".
    /// Nil for a stream that ends without a byte, which QUIC can hand over beside a real one.
    static func receiveRequest(_ connection: NWConnection) async throws -> (request: Data, channel: Bool)? {
        guard let first = try await read(1, from: connection) else { return nil }
        if first.first == 0 {
            guard let rest = try await read(3, from: connection) else { throw LinkError("The request was cut short.") }
            let length = Int((first + rest).withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
            guard length <= requestLimit, let request = try await read(length, from: connection) else {
                throw LinkError("The request was too large or cut short.")
            }
            return (request, true)
        }
        return (first + (try await receive(connection, limit: requestLimit)), false)
    }

    /// Reads one whole message: everything until the peer finishes its side of the stream.
    static func receive(_ connection: NWConnection, limit: Int, heard: (@Sendable () -> Void)? = nil) async throws -> Data {
        var data = Data()
        while true {
            let (chunk, complete) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool), Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { chunk, _, complete, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: (chunk, complete)) }
                }
            }
            if let chunk {
                data.append(chunk)
                LinkSessions.heard(on: connection)
                heard?()
            }
            guard data.count <= limit else { throw LinkError("The message is too large.") }
            if complete || chunk == nil { return data }
        }
    }

    /// Reads exactly `count` bytes, or nil if the peer finished before sending any.
    static func read(_ count: Int, from connection: NWConnection, heard: (@Sendable () -> Void)? = nil) async throws -> Data? {
        var data = Data()
        while data.count < count {
            let (chunk, complete) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool), Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: count - data.count) { chunk, _, complete, error in
                    // A finish that carries no bytes can arrive as "no message available" instead.
                    if case .posix(.ENODATA)? = error { continuation.resume(returning: (chunk, true)) }
                    else if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: (chunk, complete)) }
                }
            }
            if let chunk {
                data.append(chunk)
                LinkSessions.heard(on: connection)
                heard?()
            }
            if complete && data.count < count {
                if data.isEmpty { return nil }
                throw LinkError("The Hub closed the stream mid-message.")
            }
        }
        return data
    }

    /// A pushed frame: its length as four big-endian bytes, then the bytes. An empty frame keeps the stream alive.
    static func frame(_ payload: Data) -> Data {
        var length = UInt32(payload.count).bigEndian
        return Data(bytes: &length, count: 4) + payload
    }

    static func send(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            do {
                try HubOpening.beginWrite {
                    connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    })
                }
            } catch { continuation.resume(throwing: error) }
        }
    }
}

/// An open stream the Hub pushes frames down until either side closes it, over QUIC.
public final class LinkStream: LinkServerStream, @unchecked Sendable {
    public static let keepAliveInterval = LinkLimits.keepAlive
    static let closeGrace = LinkLimits.closeGrace
    /// How much a channel's client may send before anyone listens.
    static let unreadLimit = LinkQUIC.requestLimit

    public let peer: LinkPublicKey
    private let connection: NWConnection
    private let lock = NSLock()
    private var closed = false
    private var closeHandlers: [@Sendable () -> Void] = []
    private var timer: DispatchSourceTimer?
    /// Frames a channel's client sent before anyone listened, and who listens.
    private var received: [Data] = []
    private var frameHandler: (@Sendable (Data) -> Void)?
    private var unsent = 0

    init(peer: LinkPublicKey, connection: NWConnection) {
        self.peer = peer
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: LinkQUIC.queue)
        timer.schedule(deadline: .now() + Self.keepAliveInterval, repeating: Self.keepAliveInterval)
        timer.setEventHandler { [weak self] in self?.send(Data()) }
        timer.resume()
        self.timer = timer
    }

    public var isClosed: Bool { lock.withLock { closed } }

    /// Bytes sent that the network has not taken yet: how far behind the device is.
    public var pendingBytes: Int { lock.withLock { unsent } }

    /// Takes the frames a channel's client sends, including any sent before this was set.
    public func onFrame(_ handler: @escaping @Sendable (Data) -> Void) {
        let waiting = lock.withLock { () -> [Data] in
            frameHandler = handler
            defer { received = [] }
            return received
        }
        waiting.forEach(handler)
    }

    /// Reads the client's frames until it finishes or the stream ends.
    func readFrames() {
        Task { [connection] in
            while let header = try? await LinkQUIC.read(4, from: connection) {
                let length = Int(header.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
                guard length <= LinkQUIC.requestLimit else { break }
                // Empty frames only keep the stream alive.
                guard length > 0 else { continue }
                guard let payload = try? await LinkQUIC.read(length, from: connection) else { break }
                let (handler, overflowing) = lock.withLock { () -> ((@Sendable (Data) -> Void)?, Bool) in
                    if frameHandler == nil {
                        received.append(payload)
                        return (nil, received.reduce(0) { $0 + $1.count } > Self.unreadLimit)
                    }
                    return (frameHandler, false)
                }
                if overflowing {
                    lock.withLock { received = [] }
                    connection.cancel()
                    break
                }
                handler?(payload)
            }
        }
    }

    /// Runs once when the stream ends, at once if it already has.
    public func onClose(_ handler: @escaping @Sendable () -> Void) {
        let run = lock.withLock { () -> Bool in
            if closed { return true }
            closeHandlers.append(handler)
            return false
        }
        if run { handler() }
    }

    public func send(_ payload: Data) {
        guard !isClosed else { return }
        let frame = LinkQUIC.frame(payload)
        lock.withLock { unsent += frame.count }
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            self?.lock.withLock { self?.unsent -= frame.count }
            if error != nil { self?.connection.cancel() }
        })
    }

    public func close() {
        guard !isClosed else { return }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.finish()
        })
    }

    private func finish() {
        let handlers = lock.withLock { () -> [@Sendable () -> Void] in
            guard !closed else { return [] }
            closed = true
            defer { closeHandlers = [] }
            return closeHandlers
        }
        timer?.cancel()
        handlers.forEach { $0() }
    }
}

/// Accepts QUIC connections only from keys `admits` lets in, refused during the handshake so
/// nothing a stranger sends is read, and hands each request to `handler` with the sender's
/// key, which is how the Hub knows which device is asking.
public final class LinkServer: LinkListening, @unchecked Sendable {
    /// A QUIC listener, as the Hub opens one on a Mac.
    public static let listen: LinkListen = { try LinkServer(identity: $0, port: $1, admits: $2, handler: $3) }

    public typealias Handler = @Sendable (LinkPublicKey, Data) async -> LinkReply

    private var listener: NWListener?
    let parameters: NWParameters
    private let peerTrust: LinkPeerTrust
    private let requestedPort: NWEndpoint.Port
    private let admits: @Sendable (LinkPublicKey) -> Bool
    private let handler: Handler
    private let lock = NSLock()
    private var streams: [ObjectIdentifier: NWConnection] = [:]
    private var pushed: [ObjectIdentifier: LinkStream] = [:]

    public init(identity: LinkIdentity, port: UInt16, admits: @escaping @Sendable (LinkPublicKey) -> Bool,
                handler: @escaping Handler) throws {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw LinkError("The port is not valid.") }
        parameters = try LinkQUIC.parameters(identity: identity, verify: admits)
        peerTrust = identity.peerTrust
        requestedPort = port
        self.admits = admits
        self.handler = handler
    }

    /// Returns once the port is open.
    public func bind(to host: String?) throws {
        guard listener == nil else { throw LinkError("Stop the listener before changing its binding.") }
        guard host == nil || LinkNetwork.canonicalIP(host!) != nil else { throw LinkError("The binding must be a numeric IP address.") }
        parameters.requiredLocalEndpoint = host.map { .hostPort(host: NWEndpoint.Host($0), port: requestedPort) }
        // Without it, macOS refuses the same port on a second address, as on 127.0.0.1 and ::1, which a Mac Server opens by
        // default. An address that is taken is still refused.
        parameters.allowLocalEndpointReuse = host != nil
    }

    public func start() async throws {
        do {
            // An explicit endpoint already supplies its port. Network.framework rejects a second fixed port.
            let port = parameters.requiredLocalEndpoint == nil ? requestedPort : .any
            if port != .any { try await Self.refuseIfHeld(port) }
            let listener = try NWListener(using: parameters, on: port)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] stream in self?.accept(stream) }
            try await Self.ready(listener)
        } catch NWError.posix(.EADDRINUSE) {
            throw LinkListenError.addressInUse
        }
    }

    /// Network.framework opens all addresses beside one whose listener shares the port, as a Mac Server's do, and that one
    /// then keeps what is meant for this. A listener tried on each address is refused by one that is there, and not by the
    /// connections of a Hub just quit, which are still closing.
    private static func refuseIfHeld(_ port: NWEndpoint.Port) async throws {
        for host in Set(LinkInterfaceAddress.system().map(\.address)).union(["127.0.0.1", "::1"]) {
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
            parameters.allowLocalEndpointReuse = true
            guard let probe = try? NWListener(using: parameters, on: .any) else { continue }
            probe.newConnectionHandler = { $0.cancel() }
            defer { probe.cancel() }
            do { try await ready(probe) } catch NWError.posix(.EADDRINUSE) { throw LinkListenError.addressInUse } catch {}
        }
    }

    private static func ready(_ listener: NWListener) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume() }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                case .waiting(let error): once.run { continuation.resume(throwing: error) }
                case .cancelled: once.run { continuation.resume(throwing: LinkError("The Hub stopped listening.")) }
                default: break
                }
            }
            listener.start(queue: LinkQUIC.queue)
        }
    }

    public var port: UInt16? { listener?.port?.rawValue }

    public func stop() {
        listener?.cancel()
        listener = nil
        let open = lock.withLock { () -> [LinkStream] in
            streams.values.forEach { $0.cancel() }
            streams.removeAll()
            defer { pushed.removeAll() }
            return Array(pushed.values)
        }
        open.forEach { $0.close() }
    }

    /// Ends the open streams of keys `admits` no longer lets in, such as a removed device's. A
    /// request in flight is left to its answer, which may be what closed the door, as a used invitation.
    public func disconnectRefused() {
        let open = lock.withLock { Array(pushed.values) }
        for stream in open where !admits(stream.peer) { stream.close() }
    }

    private func accept(_ stream: NWConnection) {
        let id = ObjectIdentifier(stream)
        lock.withLock { streams[id] = stream }
        stream.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                Task { await self?.serve(stream) }
            case .failed, .cancelled:
                self?.lock.withLock { _ = self?.streams.removeValue(forKey: id) }
            default: break
            }
        }
        stream.start(queue: LinkQUIC.queue)
    }

    private func serve(_ stream: NWConnection) async {
        guard let key = LinkQUIC.peerKey(of: stream) else {
            stream.cancel()
            return
        }
        // A connection outlives the handshake that let it in, so each stream is checked again: a
        // removed device or a used invitation reaches nothing on the connection it already has.
        // Resetting the stream, rather than finishing it, fails the read on the device's side.
        guard admits(key), peerTrust.allows(key, postQuantumKey: nil) else {
            (stream.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata)?.streamApplicationErrorCode = 1
            stream.cancel()
            return
        }
        guard let request = try? await LinkQUIC.receiveRequest(stream) ?? nil else {
            stream.cancel()
            return
        }
        switch await handler(key, request.request) {
        case .response(let response):
            try? await LinkQUIC.send(response, on: stream)
            // A stream both sides finished never reports it, so it would stay here for good.
            // Cancelling at once can drop the answer on its way, as with a pushed stream's end.
            LinkQUIC.queue.asyncAfter(deadline: .now() + LinkStream.closeGrace) { stream.cancel() }
        case .stream(let open):
            lock.withLock { _ = streams.removeValue(forKey: ObjectIdentifier(stream)) }
            let pushed = LinkStream(peer: key, connection: stream)
            lock.withLock { self.pushed[ObjectIdentifier(pushed)] = pushed }
            pushed.onClose { [weak self] in
                self?.lock.withLock { _ = self?.pushed.removeValue(forKey: ObjectIdentifier(pushed)) }
                // Cancelling as the end goes out can drop the last frames on their way; the device
                // ends its side once it has read them, and this only catches one that never does.
                LinkQUIC.queue.asyncAfter(deadline: .now() + LinkStream.closeGrace) { stream.cancel() }
            }
            open(pushed)
            if request.channel { pushed.readFrames() }
        }
    }
}

/// Frames the Hub pushes, until the stream ends or `cancel` is called.
public final class LinkSubscription: Sendable {
    /// How long the Hub may say nothing. It writes at least every `LinkStream.keepAliveInterval`,
    /// so a stream quiet for longer has lost the Hub, which QUIC can be slow to notice, as when the
    /// device leaves the network it reached the Hub through.
    public static let silenceLimit: Duration = .seconds(LinkStream.keepAliveInterval * 2.5)

    public let frames: AsyncThrowingStream<Data, Error>
    public let endpoint: LinkEndpoint
    private let connection: NWConnection
    private let firstWord = FirstWord()

    init(connection: NWConnection, endpoint: LinkEndpoint, silenceLimit: Duration = LinkSubscription.silenceLimit) {
        self.connection = connection
        self.endpoint = endpoint
        let silence = LinkSilence(limit: silenceLimit, connection: connection)
        frames = AsyncThrowingStream { [firstWord] continuation in
            let reader = Task {
                defer { silence.stop() }
                do {
                    while let header = try await LinkQUIC.read(4, from: connection, heard: { silence.heard() }) {
                        // A Hub that refuses answers once, in JSON, instead of opening the stream; that is
                        // not the Hub taking the stream on, so it is checked for first.
                        if header.first == UInt8(ascii: "{") {
                            let rest = try await LinkQUIC.receive(connection, limit: LinkQUIC.answerLimit, heard: { silence.heard() })
                            let response = try LinkProtocol.decodeResponse(header + rest)
                            if case .failure(let message) = response { throw LinkError(message) }
                            throw LinkError("The Hub sent an unexpected answer.")
                        }
                        HubRouteHistory.current?.heard()
                        firstWord.resolve(.success(()))
                        let length = Int(header.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
                        guard length <= LinkQUIC.answerLimit else { throw LinkError("The message is too large.") }
                        // Empty frames only keep the stream alive.
                        guard length > 0 else { continue }
                        guard let payload = try await LinkQUIC.read(length, from: connection, heard: { silence.heard() }) else { break }
                        continuation.yield(payload)
                    }
                    // A stream cancelled for its silence reads as one the Hub ended.
                    if silence.hasEnded { throw LinkError("The Hub stopped answering.", isUnreachable: true) }
                    firstWord.resolve(.failure(LinkError("The Hub ended the stream.")))
                    continuation.finish()
                } catch {
                    let error = silence.hasEnded ? LinkError("The Hub stopped answering.", isUnreachable: true) : error
                    firstWord.resolve(.failure(error))
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                silence.stop()
                reader.cancel()
                connection.cancel()
            }
        }
    }

    /// Returns once the Hub first writes down the stream, even only to keep it alive, and throws
    /// if it refuses or the stream ends first. A Hub writes as soon as it has taken the stream on,
    /// so what it pushes from then on arrives.
    public func heard() async throws {
        try await withTaskCancellationHandler {
            try await firstWord.wait()
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    public func cancel() { connection.cancel() }
}

/// Ends a stream nothing has arrived on for `limit`, and the connection it is on for anything
/// that would open next, so the next try connects afresh and races every address again.
final class LinkSilence: @unchecked Sendable {
    private let lock = NSLock()
    private var lastHeard = ContinuousClock.now
    private var ended = false
    private let timer = DispatchSource.makeTimerSource(queue: LinkQUIC.queue)

    init(limit: Duration, connection: NWConnection) {
        let abandonOnSilence = !HubOpening.existingOnly
        let check = min(limit / 4, .seconds(1))
        let interval = Double(check.components.seconds) + Double(check.components.attoseconds) / 1e18
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self, lock.withLock({ () -> Bool in
                guard !self.ended, ContinuousClock.now - self.lastHeard > limit else { return false }
                self.ended = true
                return true
            }) else { return }
            timer.cancel()
            if abandonOnSilence { LinkSessions.abandon(connection) }
            connection.cancel()
        }
        timer.resume()
    }

    deinit { timer.cancel() }

    /// Whether this ended the stream.
    var hasEnded: Bool { lock.withLock { ended } }

    func heard() { lock.withLock { lastHeard = .now } }

    func stop() { timer.cancel() }
}

/// The outcome of a subscription's first read, kept for whoever waits on it.
private final class FirstWord: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var waiting: [CheckedContinuation<Void, Error>] = []

    func resolve(_ outcome: Result<Void, Error>) {
        let resumed = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            guard result == nil else { return [] }
            result = outcome
            defer { waiting = [] }
            return waiting
        }
        resumed.forEach { $0.resume(with: outcome) }
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let known = lock.withLock { () -> Result<Void, Error>? in
                if result == nil { waiting.append(continuation) }
                return result
            }
            if let known { continuation.resume(with: known) }
        }
    }
}

/// A stream both ways: the Hub pushes frames, and this side sends its own on the same stream,
/// without opening a connection for each.
public final class LinkChannel: Sendable {
    public let frames: AsyncThrowingStream<Data, Error>
    private let subscription: LinkSubscription
    private let connection: NWConnection

    init(connection: NWConnection, endpoint: LinkEndpoint) {
        self.connection = connection
        subscription = LinkSubscription(connection: connection, endpoint: endpoint)
        frames = subscription.frames
    }

    public func send(_ payload: Data) {
        connection.send(content: LinkQUIC.frame(payload), completion: .contentProcessed { [connection] error in
            if error != nil { connection.cancel() }
        })
    }

    public func cancel() { connection.cancel() }
}

/// Sends one request to a Hub whose key is pinned, trying every endpoint at once.
public enum LinkClient {
    /// A Hub stops reading a request past its limit, and a send waits until every byte is read: a
    /// larger one would wait forever, so it fails before it goes.
    static func checkSize(_ request: Data) throws {
        guard request.count <= LinkQUIC.requestLimit else { throw LinkError("This is too large to send to the Hub.") }
    }

    /// Opens a channel: the request goes as a frame, and the stream stays open both ways. One that
    /// can fill the link, as video does, takes `ownConnection`, so answers on the shared one do not
    /// queue behind it.
    public static func channel(_ request: Data, identity: LinkIdentity, hubKey: LinkPublicKey,
                               endpoints: [LinkEndpoint], timeout: Duration = .seconds(10),
                               ownConnection: Bool = false) async throws -> LinkChannel {
        try checkSize(request)
        guard !endpoints.isEmpty else { throw LinkError("The Hub has no addresses to try.", isUnreachable: true) }
        let ready: (NWConnection, LinkEndpoint)
        if ownConnection {
            ready = try await HubOpening.handshake {
                try await firstReady(endpoints, identity: identity, hubKey: hubKey, timeout: timeout)
            }
        } else {
            ready = try await LinkSessions.stream(identity: identity, hubKey: hubKey, endpoints: endpoints, timeout: timeout)
        }
        let channel = LinkChannel(connection: ready.0, endpoint: ready.1)
        do {
            try HubOpening.beginWrite { channel.send(request) }
            return channel
        } catch {
            channel.cancel()
            throw error
        }
    }

    /// Opens a stream the Hub keeps pushing frames down. It fails once the Hub says nothing for `silenceLimit`.
    public static func subscribe(_ request: Data, identity: LinkIdentity, hubKey: LinkPublicKey,
                                 endpoints: [LinkEndpoint], timeout: Duration = .seconds(10),
                                 silenceLimit: Duration = LinkSubscription.silenceLimit) async throws -> LinkSubscription {
        try checkSize(request)
        guard !endpoints.isEmpty else { throw LinkError("The Hub has no addresses to try.", isUnreachable: true) }
        let (connection, endpoint) = try await LinkSessions.stream(identity: identity, hubKey: hubKey, endpoints: endpoints, timeout: timeout)
        do {
            try await LinkQUIC.send(request, on: connection)
        } catch {
            connection.cancel()
            throw error
        }
        return LinkSubscription(connection: connection, endpoint: endpoint, silenceLimit: silenceLimit)
    }

    /// How long a request waits for the Hub to answer, or for the next piece of a long answer.
    /// The Hub answers most at once; this only ends a wait on a connection that is gone.
    public static let answerWait: Duration = .seconds(120)

    public static func exchange(_ request: Data, identity: LinkIdentity, hubKey: LinkPublicKey,
                                endpoints: [LinkEndpoint], timeout: Duration = .seconds(10),
                                answerWait: Duration = LinkClient.answerWait) async throws -> (response: Data, endpoint: LinkEndpoint) {
        try checkSize(request)
        guard !endpoints.isEmpty else { throw LinkError("The Hub has no addresses to try.", isUnreachable: true) }
        let (connection, endpoint) = try await LinkSessions.stream(identity: identity, hubKey: hubKey, endpoints: endpoints, timeout: timeout)
        defer { connection.cancel() }
        let timer = HubRouteHistory.current?.begin(endpoint, .reply)
        defer { timer?.finish(Task.isCancelled ? .cancelled : .interrupted) }
        let silence = LinkSilence(limit: answerWait, connection: connection)
        defer { silence.stop() }
        do {
            // Cancelling ends the stream, which is what ends a wait on the network.
            return try await withTaskCancellationHandler {
                try await LinkQUIC.send(request, on: connection)
                let history = HubRouteTrial.current == nil ? HubRouteHistory.current : nil
                let answer = try await LinkQUIC.receive(connection, limit: LinkQUIC.answerLimit, heard: {
                    silence.heard()
                    history?.heard()
                })
                // A stream cancelled for its silence reads as one the Hub finished.
                try Task.checkCancellation()
                if silence.hasEnded { throw LinkError("The Hub did not answer in time.", isUnreachable: true) }
                timer?.finish(.answered)
                return (answer, endpoint)
            } onCancel: {
                connection.cancel()
            }
        } catch {
            try Task.checkCancellation()
            if silence.hasEnded { throw LinkError("The Hub did not answer in time.", isUnreachable: true) }
            throw error
        }
    }

    /// Opens no more on the connection kept to the Hub, so the next request connects afresh and
    /// races every address again, as after the network changed. Streams open on it go on.
    public static func dropConnection(identity: LinkIdentity, hubKey: LinkPublicKey) {
        LinkSessions.drop(device: identity.publicKey, hub: hubKey)
    }

    /// Left to itself, Network.framework can reuse a local port from an earlier connection with
    /// the same address, even one another listener on this Mac holds by now. The handshake then
    /// waits on "address in use" until it times out, and trying again keeps the same port.
    static func anyLocalPort(_ parameters: NWParameters, for host: NWEndpoint.Host) -> NWParameters {
        let any: NWEndpoint.Host
        switch host {
        case .ipv4: any = .ipv4(.any)
        case .ipv6: any = .ipv6(.any)
        default: return parameters
        }
        let pinned = parameters.copy()
        pinned.requiredLocalEndpoint = .hostPort(host: any, port: .any)
        return pinned
    }

    /// Tries each endpoint on its own, to tell someone which ones reach the Hub. One where the
    /// handshake was refused still answered: something holding the Hub's port is there.
    public static func probe(_ endpoints: [LinkEndpoint], identity: LinkIdentity, hubKey: LinkPublicKey,
                             timeout: Duration = .seconds(5)) async -> [LinkEndpoint: Bool] {
        guard let parameters = try? LinkQUIC.parameters(identity: identity, verify: { $0 == hubKey }) else { return [:] }
        return await withTaskGroup(of: (LinkEndpoint, Bool).self) { group in
            for endpoint in Set(endpoints) {
                group.addTask { (endpoint, await answers(endpoint, using: parameters, timeout: timeout)) }
            }
            var reached: [LinkEndpoint: Bool] = [:]
            for await (endpoint, answered) in group { reached[endpoint] = answered }
            return reached
        }
    }

    private static func answers(_ endpoint: LinkEndpoint, using parameters: NWParameters, timeout: Duration) async -> Bool {
        guard let connection = connection(to: endpoint, using: parameters) else { return false }
        return await withCheckedContinuation { continuation in
            let once = Once()
            @Sendable func finish(_ answered: Bool) {
                once.run {
                    connection.cancel()
                    continuation.resume(returning: answered)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .waiting(let error) where error.isTLS, .failed(let error) where error.isTLS: finish(true)
                case .waiting:
                    LinkQUIC.queue.asyncAfter(deadline: .now() + .milliseconds(250)) {
                        if case .waiting = connection.state { connection.restart() }
                    }
                case .failed: finish(false)
                default: break
                }
            }
            connection.start(queue: LinkQUIC.queue)
            LinkQUIC.queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) { finish(false) }
        }
    }

    private static func connection(to endpoint: LinkEndpoint, using parameters: NWParameters) -> NWConnection? {
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { return nil }
        let host = NWEndpoint.Host(endpoint.host)
        return NWConnection(host: host, port: port, using: anyLocalPort(parameters, for: host))
    }

    /// The first endpoint whose handshake completes wins; the rest are cancelled.
    /// A connection that opens streams, to the first endpoint whose handshake completes.
    static func firstReadyGroup(_ endpoints: [LinkEndpoint], identity: LinkIdentity, hubKey: LinkPublicKey,
                                timeout: Duration) async throws -> (NWConnectionGroup, LinkEndpoint) {
        let parameters = try LinkQUIC.parameters(identity: identity) { $0 == hubKey }
        let deadline = ContinuousClock.now + timeout
        return try await withThrowingTaskGroup(of: (NWConnectionGroup, LinkEndpoint)?.self) { attempts in
            let preferred = HubRouteHistory.current?.preferred(in: endpoints)
            for endpoint in endpoints {
                attempts.addTask {
                    if let preferred, preferred != endpoint { try await Task.sleep(for: .milliseconds(35)) }
                    let timer = HubRouteHistory.current?.begin(endpoint, .handshake)
                    do {
                        let ready = try await group(to: endpoint, using: parameters, until: deadline)
                        timer?.finish(ready != nil ? .connected : ContinuousClock.now >= deadline ? .unanswered : .refused)
                        return ready.map { ($0, endpoint) }
                    }
                    catch is CancellationError { timer?.finish(.cancelled); throw CancellationError() }
                    catch { timer?.finish(.interrupted); return nil }
                }
            }
            var timedOut = false
            while let attempt = try await attempts.next() {
                if let winner = attempt {
                    attempts.cancelAll()
                    // A later winner of the race still connected; only the first is kept.
                    while let other = try? await attempts.next() { other?.0.cancel() }
                    return winner
                }
                timedOut = timedOut || ContinuousClock.now >= deadline
            }
            try Task.checkCancellation()
            if timedOut { throw LinkError("The Hub did not answer in time.", isUnreachable: true) }
            throw LinkError("The Hub could not be reached.", isUnreachable: true)
        }
    }

    /// Connects to one endpoint, or nil if it refuses the handshake or `deadline` passes. An
    /// attempt where nothing listens yet, as while a Hub relaunches, never says so, so a fresh
    /// one starts every second while the earlier ones keep trying; the first to connect wins.
    private static func group(to endpoint: LinkEndpoint, using parameters: NWParameters,
                              until deadline: ContinuousClock.Instant) async throws -> NWConnectionGroup? {
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { return nil }
        let host = NWEndpoint.Host(endpoint.host)
        let attempts = GroupAttempts()
        let group = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<NWConnectionGroup?, Never>) in
                @Sendable func finish(_ winner: NWConnectionGroup?) {
                    for other in attempts.finish() where other !== winner { other.cancel() }
                    continuation.resume(returning: winner)
                }
                @Sendable func attempt() {
                    if attempts.isCancelled { return finish(nil) }
                    let group = NWConnectionGroup(with: NWMultiplexGroup(to: .hostPort(host: host, port: port)),
                                                  using: anyLocalPort(parameters, for: host))
                    guard attempts.add(group) else { return group.cancel() }
                    // The Hub opens no streams of its own, and a group without this never starts.
                    group.newConnectionHandler = { $0.cancel() }
                    group.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            group.stateUpdateHandler = nil
                            if attempts.isOpen { finish(group) }
                        case .waiting(let error) where error.isTLS, .failed(let error) where error.isTLS:
                            if attempts.isOpen { finish(nil) }
                        case .cancelled:
                            if attempts.isCancelled, attempts.isOpen { finish(nil) }
                        default: break
                        }
                    }
                    group.start(queue: LinkQUIC.queue)
                    LinkQUIC.queue.asyncAfter(deadline: .now() + 1) {
                        if attempts.isOpen, ContinuousClock.now < deadline { attempt() }
                    }
                }
                LinkQUIC.queue.async { attempt() }
                let left = deadline - ContinuousClock.now
                LinkQUIC.queue.asyncAfter(deadline: .now() + Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18) {
                    if attempts.isOpen { finish(nil) }
                }
            }
        } onCancel: {
            // An attempt not started yet sees the flag instead.
            LinkQUIC.queue.async { attempts.cancel().forEach { $0.cancel() } }
        }
        if group == nil { try Task.checkCancellation() }
        return group
    }

    private static func firstReady(_ endpoints: [LinkEndpoint], identity: LinkIdentity, hubKey: LinkPublicKey,
                                   timeout: Duration) async throws -> (NWConnection, LinkEndpoint) {
        let parameters = try LinkQUIC.parameters(identity: identity) { $0 == hubKey }
        let connections = endpoints.compactMap { endpoint in connection(to: endpoint, using: parameters).map { ($0, endpoint) } }
        try Task.checkCancellation()
        // Cancelling every connection ends the wait through their handlers.
        return try await withTaskCancellationHandler {
            let ready = try await firstReady(connections, timeout: timeout)
            try LinkQUIC.checkStream(ready.0, peer: hubKey, trust: identity.peerTrust)
            return ready
        } onCancel: {
            for (connection, _) in connections { connection.cancel() }
        }
    }

    private static func firstReady(_ connections: [(NWConnection, LinkEndpoint)],
                                   timeout: Duration) async throws -> (NWConnection, LinkEndpoint) {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            let failures = Counter()
            let timers = connections.map { HubRouteHistory.current?.begin($0.1, .handshake) }
            @Sendable func finish(_ result: Result<(NWConnection, LinkEndpoint), Error>) {
                once.run {
                    for (index, (connection, _)) in connections.enumerated() {
                        if case .success(let winner) = result, winner.0 === connection {
                            timers[index]?.finish(.connected)
                            continue
                        }
                        timers[index]?.finish(.cancelled)
                        connection.cancel()
                    }
                    continuation.resume(with: result)
                }
            }
            for (index, (connection, endpoint)) in connections.enumerated() {
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: finish(.success((connection, endpoint)))
                    // Waiting stays put until told to try again, and nothing listening yet is only
                    // one reason; a refused handshake is final.
                    case .waiting(let error) where !error.isTLS:
                        LinkQUIC.queue.asyncAfter(deadline: .now() + .milliseconds(250)) {
                            if case .waiting = connection.state { connection.restart() }
                        }
                    case .failed, .waiting:
                        connection.stateUpdateHandler = nil
                        timers[index]?.finish(.interrupted)
                        if failures.increment() == connections.count {
                            finish(.failure(LinkError("The Hub could not be reached.", isUnreachable: true)))
                        }
                    // Only cancelling the task cancels a connection that has not lost the race yet.
                    case .cancelled: finish(.failure(CancellationError()))
                    default: break
                    }
                }
                connection.start(queue: LinkQUIC.queue)
            }
            LinkQUIC.queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) {
                timers.forEach { $0?.finish(.unanswered) }
                finish(.failure(LinkError("The Hub did not answer in time.", isUnreachable: true)))
            }
        }
    }
}

/// One QUIC connection from a device to its Hub, kept open while the Hub is heard from: each
/// request, subscription and channel is a stream of it, so only the first waits for a handshake.
final class LinkSession: @unchecked Sendable {
    /// How long a connection is trusted without a word from the Hub. Its subscription hears a
    /// keep-alive every ten seconds; past this the Hub may be gone, as after a relaunch, and a
    /// request on the old connection would wait for QUIC to give up on it.
    static let trust: TimeInterval = LinkStream.keepAliveInterval * 1.5

    let group: NWConnectionGroup
    let endpoint: LinkEndpoint
    private let lock = NSLock()
    private var lastHeard = Date()
    private var opened = 0
    private var open = 0
    private var ended = false
    private var retired = false

    init(group: NWConnectionGroup, endpoint: LinkEndpoint) {
        self.group = group
        self.endpoint = endpoint
    }

    var isTrusted: Bool {
        lock.withLock { !ended && !retired && opened < LinkQUIC.streamLimit && Date().timeIntervalSince(lastHeard) < Self.trust }
    }

    func heard() { lock.withLock { lastHeard = Date() } }

    /// The connection ended: nothing more opens on it.
    func end() { lock.withLock { ended = true } }

    /// Replaced by a newer connection: it keeps the streams it has, and closes after the last.
    func retire() {
        let idle = lock.withLock { () -> Bool in
            retired = true
            return open == 0
        }
        if idle { group.cancel() }
    }

    /// A new stream, ready to send on, or nil once the connection can open no more.
    func stream() async -> NWConnection? {
        guard let stream = NWConnection(from: group) else { return nil }
        lock.withLock { opened += 1 }
        let ready = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = Once()
            stream.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume(returning: true) }
                case .failed, .cancelled: once.run { continuation.resume(returning: false) }
                default: break
                }
            }
            stream.start(queue: LinkQUIC.queue)
            // A stream opens without a word on the network; one that does not has nowhere to go.
            LinkQUIC.queue.asyncAfter(deadline: .now() + 2) { once.run { continuation.resume(returning: false) } }
        }
        guard ready else {
            stream.cancel()
            return nil
        }
        lock.withLock { open += 1 }
        LinkSessions.track(stream, in: self)
        stream.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close(stream)
            default: break
            }
        }
        return stream
    }

    private func close(_ stream: NWConnection) {
        LinkSessions.untrack(stream)
        let last = lock.withLock { () -> Bool in
            open -= 1
            return retired && open == 0
        }
        if last { group.cancel() }
    }
}

/// The connection each device keeps to each Hub it talks to.
enum LinkSessions {
    private struct Key: Hashable {
        let device: LinkPublicKey
        let hub: LinkPublicKey
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var sessions: [Key: LinkSession] = [:]
    nonisolated(unsafe) private static var revisions: [Key: UInt] = [:]
    nonisolated(unsafe) private static var streams: [ObjectIdentifier: LinkSession] = [:]
    nonisolated(unsafe) private static var connected: [LinkPublicKey: Int] = [:]

    /// How many connections have been made to `hub`, each costing a handshake.
    static func handshakes(to hub: LinkPublicKey) -> Int { lock.withLock { connected[hub] ?? 0 } }

    /// A stream to the Hub on the connection kept to it, connecting first if there is none it
    /// trusts. A connection that can no longer open one is replaced once: nothing was sent on
    /// it yet, so nothing can arrive twice.
    static func stream(identity: LinkIdentity, hubKey: LinkPublicKey, endpoints: [LinkEndpoint],
                       timeout: Duration) async throws -> (NWConnection, LinkEndpoint) {
        let key = Key(device: identity.publicKey, hub: hubKey)
        for _ in 0..<2 {
            let revision = lock.withLock { revisions[key] }
            let session = try await session(for: key, identity: identity, endpoints: endpoints, timeout: timeout)
            if let stream = await session.stream() {
                guard lock.withLock({ revisions[key] == revision }) else {
                    stream.cancel()
                    throw HubOpening.Moved()
                }
                try LinkQUIC.checkStream(stream, peer: hubKey, trust: identity.peerTrust)
                return (stream, session.endpoint)
            }
            session.end()
            replace(session, for: key, with: nil)
        }
        throw LinkError("The Hub could not be reached.", isUnreachable: true)
    }

    static func heard(on stream: NWConnection) {
        lock.withLock { streams[ObjectIdentifier(stream)] }?.heard()
    }

    static func current(device: LinkPublicKey, hub: LinkPublicKey) -> LinkEndpoint? {
        lock.withLock { sessions[Key(device: device, hub: hub)]?.endpoint }
    }

    /// Forgets the connection to `hub`. It closes after the last stream open on it.
    static func drop(device: LinkPublicKey, hub: LinkPublicKey, invalidatePending: Bool = true) {
        let key = Key(device: device, hub: hub)
        let old = lock.withLock {
            if invalidatePending { revisions[key, default: 0] &+= 1 }
            return sessions.removeValue(forKey: key)
        }
        old?.retire()
    }

    /// Forgets the connection `stream` is on, which went quiet.
    static func abandon(_ stream: NWConnection) {
        let found = lock.withLock { () -> (Key, LinkSession)? in
            guard let session = streams[ObjectIdentifier(stream)] else { return nil }
            return sessions.first { $0.value === session }.map { ($0.key, session) }
        }
        guard let (key, session) = found else { return }
        session.end()
        replace(session, for: key, with: nil)
    }

    static func track(_ stream: NWConnection, in session: LinkSession) {
        lock.withLock { streams[ObjectIdentifier(stream)] = session }
    }

    static func untrack(_ stream: NWConnection) {
        lock.withLock { _ = streams.removeValue(forKey: ObjectIdentifier(stream)) }
    }

    private static func session(for key: Key, identity: LinkIdentity, endpoints: [LinkEndpoint],
                                timeout: Duration) async throws -> LinkSession {
        try Task.checkCancellation()
        let (cached, revision) = lock.withLock { (sessions[key], revisions[key]) }
        if HubRouteTrial.current == nil, let kept = cached, kept.isTrusted, endpoints.contains(kept.endpoint) { return kept }
        guard !HubOpening.existingOnly else { throw CancellationError() }
        let (group, endpoint) = try await HubOpening.handshake {
            try await LinkClient.firstReadyGroup(endpoints, identity: identity, hubKey: key.hub, timeout: timeout)
        }
        let session = LinkSession(group: group, endpoint: endpoint)
        group.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                session.end()
                replace(session, for: key, with: nil)
            default: break
            }
        }
        if let trial = HubRouteTrial.current {
            trial.stage { accept in
                let switched = lock.withLock {
                    guard accept, revisions[key] == revision, sessions[key] === cached, session.isTrusted else { return false }
                    sessions[key] = session
                    connected[key.hub, default: 0] += 1
                    return true
                }
                if switched { cached?.retire() } else { session.retire() }
                return switched
            }
            return session
        }
        do {
            let old = try lock.withLock { () throws -> LinkSession? in
                try Task.checkCancellation()
                guard revisions[key] == revision else { throw HubOpening.Moved() }
                connected[key.hub, default: 0] += 1
                return sessions.updateValue(session, forKey: key)
            }
            old?.retire()
        } catch {
            session.retire()
            throw error
        }
        return session
    }

    /// Puts `next` in place of `old`, unless another connection already took its place.
    private static func replace(_ old: LinkSession?, for key: Key, with next: LinkSession?) {
        let replaced = lock.withLock { () -> Bool in
            guard sessions[key] === old else { return false }
            sessions[key] = next
            return true
        }
        if replaced { old?.retire() }
    }
}

/// The connections tried at once to one endpoint. Touched only on LinkQUIC.queue, except to finish.
private final class GroupAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var groups: [NWConnectionGroup] = []
    private var open = true
    private var cancelled = false

    var isOpen: Bool { lock.withLock { open } }
    var isCancelled: Bool { lock.withLock { cancelled } }

    func add(_ group: NWConnectionGroup) -> Bool {
        lock.withLock {
            if open { groups.append(group) }
            return open
        }
    }

    /// Closes the race, returning every attempt; only the first caller gets them.
    func finish() -> [NWConnectionGroup] {
        lock.withLock {
            guard open else { return [] }
            open = false
            defer { groups = [] }
            return groups
        }
    }

    /// Ends every attempt without picking one; the waiting side finishes as they report it.
    func cancel() -> [NWConnectionGroup] {
        lock.withLock {
            cancelled = true
            return groups
        }
    }
}

final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        if first { body() }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.withLock { value += 1; return value } }
}

private extension NWError {
    var isTLS: Bool {
        if case .tls = self { return true }
        return false
    }
}
#endif
