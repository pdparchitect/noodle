// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(Windows)
import CNoodleQUIC
import Foundation
import HubWire

/// A device's link to its Hub on Linux, over msquic, with the calls Apple platforms make over
/// Network.framework: the Hub is pinned by key during the handshake, before anything is sent; each
/// request is a stream of one connection kept to the Hub; pushed frames and channels work as there.
public enum LinkClient {
    /// What a device reads from the Hub: answers and pushed frames can be far larger than any request.
    static let answerLimit = 64 << 20

    /// How long a request waits for the Hub to answer, or for the next piece of a long answer.
    public static let answerWait: Duration = .seconds(120)

    /// A Hub stops reading a request past its limit, so a larger one fails before it goes.
    static func checkSize(_ request: Data) throws {
        guard request.count <= LinkLimits.request else { throw LinkError("This is too large to send to the Hub.") }
    }

    public static func exchange(_ request: Data, identity: LinkIdentity, hubKey: LinkPublicKey,
                                endpoints: [LinkEndpoint], timeout: Duration = .seconds(10),
                                answerWait: Duration = LinkClient.answerWait) async throws -> (response: Data, endpoint: LinkEndpoint) {
        try checkSize(request)
        let (stream, endpoint) = try await LinkSessions.open(request, finish: true, identity: identity, hubKey: hubKey,
                                                             endpoints: endpoints, timeout: timeout)
        defer { stream.cancel() }
        let timer = HubRouteHistory.current?.begin(endpoint, .reply)
        defer { timer?.finish(Task.isCancelled ? .cancelled : .interrupted) }
        var answer = Data()
        do {
            try await withTaskCancellationHandler {
                while let piece = try await stream.next(within: answerWait) {
                    if HubRouteTrial.current == nil { HubRouteHistory.current?.heard() }
                    answer += piece
                    guard answer.count <= answerLimit else { throw LinkError("The message is too large.") }
                }
                try Task.checkCancellation()
            } onCancel: { stream.cancel() }
        } catch LinkStreamError.silent {
            throw LinkError("The Hub did not answer in time.", isUnreachable: true)
        }
        timer?.finish(.answered)
        return (answer, endpoint)
    }

    /// Opens a stream the Hub keeps pushing frames down. It fails once the Hub says nothing for `silenceLimit`.
    public static func subscribe(_ request: Data, identity: LinkIdentity, hubKey: LinkPublicKey,
                                 endpoints: [LinkEndpoint], timeout: Duration = .seconds(10),
                                 silenceLimit: Duration = LinkSubscription.silenceLimit) async throws -> LinkSubscription {
        try checkSize(request)
        let (stream, endpoint) = try await LinkSessions.open(request, finish: true, identity: identity, hubKey: hubKey,
                                                             endpoints: endpoints, timeout: timeout)
        return LinkSubscription(stream: stream, endpoint: endpoint, silenceLimit: silenceLimit)
    }

    /// Opens a channel: the request goes as a frame, and the stream stays open both ways. One that
    /// can fill the link takes `ownConnection`, so answers on the shared one do not queue behind it.
    public static func channel(_ request: Data, identity: LinkIdentity, hubKey: LinkPublicKey,
                               endpoints: [LinkEndpoint], timeout: Duration = .seconds(10),
                               ownConnection: Bool = false) async throws -> LinkChannel {
        try checkSize(request)
        let (stream, endpoint) = try await LinkSessions.open(LinkSessions.frame(request), finish: false, identity: identity,
                                                             hubKey: hubKey, endpoints: endpoints, timeout: timeout,
                                                             ownConnection: ownConnection)
        return LinkChannel(stream: stream, endpoint: endpoint)
    }

    /// Opens no more on the connection kept to the Hub, so the next request connects afresh and
    /// tries every address again. Streams open on it go on.
    public static func dropConnection(identity: LinkIdentity, hubKey: LinkPublicKey) {
        LinkSessions.drop(device: identity.publicKey, hub: hubKey)
    }
}

/// Frames the Hub pushes, until the stream ends or `cancel` is called.
public final class LinkSubscription: Sendable {
    /// How long the Hub may say nothing: it writes at least every keep-alive, so a stream quiet for
    /// longer has lost the Hub.
    public static let silenceLimit: Duration = .seconds(LinkLimits.keepAlive * 2.5)

    public let frames: AsyncThrowingStream<Data, Error>
    public let endpoint: LinkEndpoint
    private let stream: LinkQUICStream
    private let firstWord = LinkFirstWord()

    init(stream: LinkQUICStream, endpoint: LinkEndpoint, silenceLimit: Duration = LinkSubscription.silenceLimit) {
        self.stream = stream
        self.endpoint = endpoint
        frames = AsyncThrowingStream { [firstWord] continuation in
            let reader = Task {
                do {
                    while let header = try await stream.read(4, within: silenceLimit) {
                        // A Hub that refuses answers once, in JSON, instead of opening the stream; that is
                        // not the Hub taking the stream on, so it is checked for first.
                        if header.first == UInt8(ascii: "{") {
                            var answer = header
                            while let piece = try await stream.next(within: silenceLimit) {
                                answer += piece
                                guard answer.count <= LinkClient.answerLimit else { throw LinkError("The message is too large.") }
                            }
                            if case .failure(let message) = try LinkProtocol.decodeResponse(answer) { throw LinkError(message) }
                            throw LinkError("The Hub sent an unexpected answer.")
                        }
                        HubRouteHistory.current?.heard()
                        firstWord.resolve(.success(()))
                        let length = Int(header.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
                        guard length <= LinkClient.answerLimit else { throw LinkError("The message is too large.") }
                        // Empty frames only keep the stream alive.
                        guard length > 0 else { continue }
                        guard let payload = try await stream.read(length, within: silenceLimit) else { break }
                        continuation.yield(payload)
                    }
                    firstWord.resolve(.failure(LinkError("The Hub ended the stream.")))
                    continuation.finish()
                } catch {
                    let error = error as? LinkStreamError == .silent ? LinkError("The Hub stopped answering.", isUnreachable: true) : error
                    firstWord.resolve(.failure(error))
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                stream.cancel()
            }
        }
    }

    /// Returns once the Hub first writes down the stream, even only to keep it alive, and throws if
    /// it refuses or the stream ends first.
    public func heard() async throws {
        try await withTaskCancellationHandler {
            try await firstWord.wait()
        } onCancel: { [stream] in
            stream.cancel()
        }
    }

    public func cancel() { stream.cancel() }
}

/// A stream both ways: the Hub pushes frames, and this side sends its own on the same stream.
public final class LinkChannel: Sendable {
    public let frames: AsyncThrowingStream<Data, Error>
    private let subscription: LinkSubscription
    private let stream: LinkQUICStream

    init(stream: LinkQUICStream, endpoint: LinkEndpoint) {
        self.stream = stream
        subscription = LinkSubscription(stream: stream, endpoint: endpoint)
        frames = subscription.frames
    }

    public func send(_ payload: Data) {
        if !stream.send(LinkSessions.frame(payload), finish: false) { stream.cancel() }
    }

    public func cancel() { stream.cancel() }
}

/// Settles once, for everyone waiting on the Hub's first word down a stream.
private final class LinkFirstWord: @unchecked Sendable {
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

enum LinkStreamError: Error, Equatable {
    /// Nothing came for as long as the reader would wait.
    case silent
}

/// One stream of a connection to the Hub. Reads wait on a thread of their own, since msquic's
/// client hands bytes over to a waiting read; the connection stays open while the stream does.
final class LinkQUICStream: @unchecked Sendable {
    private let handle: OpaquePointer
    private let connection: LinkQUICConnection
    private let queue = DispatchQueue(label: "HubLink.stream")
    private let lock = NSLock()
    private var cancelled = false
    private var unread = Data()

    init(handle: OpaquePointer, connection: LinkQUICConnection) {
        self.handle = handle
        self.connection = connection
    }

    deinit { nq_stream_release(handle) }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// The next bytes the Hub sent; nil once it finished its side. Throws when the stream fails,
    /// is cancelled, or nothing comes for `silence`.
    func next(within silence: Duration) async throws -> Data? {
        let held = lock.withLock { () -> Data? in
            defer { unread = Data() }
            return unread.isEmpty ? nil : unread
        }
        if let held { return held }
        // Timing out an advisory status check must not evict the route under active streams.
        let expireOnSilence = !HubOpening.existingOnly
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                let deadline = ContinuousClock.now + silence
                var buffer = [UInt8](repeating: 0, count: 65_536)
                while true {
                    if isCancelled { return continuation.resume(throwing: CancellationError()) }
                    let count = nq_client_read(handle, &buffer, buffer.count, 250)
                    if count > 0 {
                        connection.heard()
                        return continuation.resume(returning: Data(buffer[0..<count]))
                    }
                    if count == 0 { return continuation.resume(returning: nil) }
                    if count == -1 {
                        return continuation.resume(throwing: isCancelled ? CancellationError()
                            : LinkError("The connection to the Hub was lost.", isUnreachable: true))
                    }
                    if ContinuousClock.now >= deadline {
                        if expireOnSilence { connection.expire() }
                        return continuation.resume(throwing: LinkStreamError.silent)
                    }
                }
            }
        }
    }

    /// Exactly `count` bytes, or nil when the Hub finished before any of them came.
    func read(_ count: Int, within silence: Duration) async throws -> Data? {
        var bytes = Data()
        while bytes.count < count {
            guard let piece = try await next(within: silence) else {
                if bytes.isEmpty { return nil }
                throw LinkError("The Hub ended the stream midway.")
            }
            bytes += piece
        }
        if bytes.count > count {
            let rest = bytes.subdata(in: bytes.startIndex + count..<bytes.endIndex)
            lock.withLock { unread = rest + unread }
            bytes = bytes.prefix(count)
        }
        return Data(bytes)
    }

    func send(_ bytes: Data, finish: Bool) -> Bool {
        bytes.withUnsafeBytes { nq_stream_send(handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, finish ? 1 : 0) } == 0
    }

    func cancel() {
        let first = lock.withLock { () -> Bool in
            defer { cancelled = true }
            return !cancelled
        }
        if first { nq_stream_reset(handle, 0) }
    }
}

/// One QUIC connection from a device to its Hub. It closes once nothing holds it: neither the
/// connections kept nor a stream open on it.
final class LinkQUICConnection: @unchecked Sendable {
    let handle: OpaquePointer
    let endpoint: LinkEndpoint

    let peer: LinkCertificatePeer
    let localAuthenticationKey: Data?

    init(handle: OpaquePointer, endpoint: LinkEndpoint, peer: LinkCertificatePeer, identity: LinkIdentity) {
        self.handle = handle
        self.endpoint = endpoint
        self.peer = peer
        self.localAuthenticationKey = identity.postQuantumPrivateKey?.publicKey.rawRepresentation
    }

    deinit {
        let handle = handle
        // Closing waits for the Hub to agree, which no caller should wait for.
        DispatchQueue.global().async { nq_client_close(handle) }
    }

    private let lock = NSLock()
    private var lastHeard: ContinuousClock.Instant? = .now

    func heard() { lock.withLock { if lastHeard != nil { lastHeard = .now } } }
    func expire() { lock.withLock { lastHeard = nil } }
    var isOpen: Bool {
        lock.withLock {
            guard let lastHeard else { return false }
            return ContinuousClock.now - lastHeard < .seconds(LinkLimits.keepAlive * 1.5)
        } && nq_client_is_closed(handle) == 0
    }

    func open(_ bytes: Data, finish: Bool) -> LinkQUICStream? {
        let stream = bytes.withUnsafeBytes {
            nq_client_open(handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, finish ? 1 : 0)
        }
        return stream.map { LinkQUICStream(handle: $0, connection: self) }
    }
}

/// One hostname in a connection race. Keep the original endpoint for the cache and route history.
final class HubAddressRace: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    let addresses: [String]

    init(_ host: String) {
        var families = ([String](), [String]())
        withUnsafeMutablePointer(to: &families) { pointer in
            nq_resolve(host, pointer) { context, name, ipv6 in
                guard let context, let name else { return }
                let lists = context.assumingMemoryBound(to: ([String], [String]).self)
                let address = String(cString: name)
                if ipv6 != 0 { lists.pointee.0.append(address) }
                else { lists.pointee.1.append(address) }
            }
        }
        addresses = Self.ordered(ipv6: families.0, ipv4: families.1)
    }

    /// Each handshake occupies a worker until it returns. Limit a name to six distinct addresses.
    static func ordered(ipv6: [String], ipv4: [String]) -> [String] {
        var result: [String] = []
        var six = ipv6.makeIterator(), four = ipv4.makeIterator()
        while result.count < 6 {
            let previous = result.count
            while let address = six.next() {
                if !result.contains(address) { result.append(address); break }
            }
            if result.count == 6 { break }
            while let address = four.next() {
                if !result.contains(address) { result.append(address); break }
            }
            if result.count == previous { break }
        }
        return result
    }

    var count: Int { addresses.count }

    /// A refusal and the timer can arrive together. Only one may start the next address.
    func start(_ index: Int = 0, attempt: @escaping @Sendable (String) -> Bool) {
        guard index < count, lock.withLock({
            guard next == index else { return false }
            next += 1
            return true
        }) else { return }
        if index + 1 < count {
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(250)) {
                self.start(index + 1, attempt: attempt)
            }
        }
        if !attempt(addresses[index]), index + 1 < count {
            DispatchQueue.global().async { self.start(index + 1, attempt: attempt) }
        }
    }
}

/// The connection each device keeps to each Hub it talks to, and how one is made: every address
/// at once, the first whose handshake shows the pinned key winning.
enum LinkSessions {
    private struct Key: Hashable {
        let device: LinkPublicKey
        let hub: LinkPublicKey
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var connections: [Key: LinkQUICConnection] = [:]
    nonisolated(unsafe) private static var revisions: [Key: UInt] = [:]
    /// Each identity's certificate, made once: making one signs it.
    nonisolated(unsafe) private static var certificates: [Data: (certificate: String, key: String)] = [:]

    static func frame(_ payload: Data) -> Data {
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) } + payload
    }

    /// A stream carrying `bytes`, on the connection kept to the Hub, or a new one if that has ended.
    static func open(_ bytes: Data, finish: Bool, identity: LinkIdentity, hubKey: LinkPublicKey, endpoints: [LinkEndpoint],
                     timeout: Duration, ownConnection: Bool = false) async throws -> (LinkQUICStream, LinkEndpoint) {
        guard !endpoints.isEmpty else { throw LinkError("The Hub has no addresses to try.", isUnreachable: true) }
        let key = Key(device: identity.publicKey, hub: hubKey)
        try Task.checkCancellation()
        let (cached, revision) = lock.withLock { (connections[key], revisions[key]) }
        if HubRouteTrial.current == nil, !ownConnection, let kept = cached, endpoints.contains(kept.endpoint), kept.isOpen,
           kept.localAuthenticationKey == identity.postQuantumPrivateKey?.publicKey.rawRepresentation,
           (try? identity.peerTrust.commit(kept.peer.key, postQuantumKey: kept.peer.postQuantumKey)) != nil,
           let stream = try HubOpening.beginWrite({ kept.open(bytes, finish: finish) }) {
            return (stream, kept.endpoint)
        }
        guard !HubOpening.existingOnly else { throw CancellationError() }
        let connection = try await HubOpening.handshake {
            try await connect(identity: identity, hubKey: hubKey, endpoints: endpoints, timeout: timeout)
        }
        try Task.checkCancellation()
        try lock.withLock {
            guard revisions[key] == revision else { throw HubOpening.Moved() }
            if let trial = HubRouteTrial.current {
                trial.stage { accept in
                    lock.withLock {
                        guard accept, revisions[key] == revision, connections[key] === cached, connection.isOpen else { return false }
                        connections[key] = connection
                        return true
                    }
                }
            } else if !ownConnection { connections[key] = connection }
        }
        guard let stream = try HubOpening.beginWrite({ connection.open(bytes, finish: finish) }) else {
            throw LinkError("The Hub could not be reached.", isUnreachable: true)
        }
        return (stream, connection.endpoint)
    }

    static func current(device: LinkPublicKey, hub: LinkPublicKey) -> LinkEndpoint? {
        lock.withLock { connections[Key(device: device, hub: hub)]?.endpoint }
    }

    static func drop(device: LinkPublicKey, hub: LinkPublicKey, invalidatePending: Bool = true) {
        let key = Key(device: device, hub: hub)
        lock.withLock {
            if invalidatePending { revisions[key, default: 0] &+= 1 }
            connections[key] = nil
        }
    }

    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<LinkQUICConnection, Error>?
        private var timers: [HubRouteHistory.Timer] = []
        private var left: Int
        private var answered = false
        private var cancelled = false

        init(entrants: Int) { left = entrants }

        var isOpen: Bool { lock.withLock { continuation != nil } }

        func begin(_ endpoint: LinkEndpoint, history: HubRouteHistory?) -> HubRouteHistory.Timer? {
            lock.withLock {
                guard continuation != nil, let history else { return nil }
                let timer = history.begin(endpoint, .handshake)
                timers.append(timer)
                return timer
            }
        }

        func expand(to count: Int) {
            lock.withLock { left += count - 1 }
        }

        func start(_ waiting: CheckedContinuation<LinkQUICConnection, Error>) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else {
                waiting.resume(throwing: CancellationError())
                return false
            }
            continuation = waiting
            return true
        }

        func cancel() {
            let waiting = lock.withLock {
                cancelled = true
                timers.forEach { $0.finish(.cancelled) }
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(throwing: CancellationError())
        }
        /// The first connection wins; one that comes after it closes as it goes. When every address
        /// has failed, the Hub could not be reached, or did not answer at all.
        func finish(_ connection: LinkQUICConnection?, answered: Bool, timer: HubRouteHistory.Timer? = nil, expired: Bool = false) {
            lock.lock()
            guard let waiting = continuation else { return lock.unlock() }
            timer?.finish(connection != nil ? .connected : (answered ? .refused : .unanswered))
            if !expired { left -= 1 }
            self.answered = self.answered || answered
            guard connection != nil || left == 0 || expired else { return lock.unlock() }
            continuation = nil
            // Only waiting rows change. Native shutdown may outlast the winning handshake by seconds.
            timers.forEach { $0.finish(expired ? .unanswered : .cancelled) }
            let anyAnswered = self.answered
            lock.unlock()
            if let connection { return waiting.resume(returning: connection) }
            waiting.resume(throwing: anyAnswered ? LinkError("The Hub could not be reached.", isUnreachable: true)
                                                 : LinkError("The Hub did not answer in time.", isUnreachable: true))
        }
    }

    /// Whom a handshake is with: the key its certificate must carry.
    private final class Pin {
        let key: LinkPublicKey
        let trust: LinkPeerTrust
        // nq_connect synchronizes the verify callback and its return with the client mutex.
        var verified: LinkCertificatePeer?

        init(_ key: LinkPublicKey, trust: LinkPeerTrust) {
            self.key = key
            self.trust = trust
        }

        func verify(_ certificate: [UInt8]) -> Bool {
            guard let peer = LinkCertificate.peer(of: certificate), peer.key == key,
                  trust.allows(key, postQuantumKey: peer.postQuantumKey) else { return false }
            verified = peer
            return true
        }
    }

    private static func connect(identity: LinkIdentity, hubKey: LinkPublicKey, endpoints: [LinkEndpoint],
                                timeout: Duration) async throws -> LinkQUICConnection {
        let pem = try lock.withLock { () throws -> (certificate: String, key: String) in
            let certificateKey = identity.publicKey.x963 + (identity.postQuantumPrivateKey?.publicKey.rawRepresentation ?? Data())
            if let made = certificates[certificateKey] { return made }
            let made = try LinkCertificate.pem(for: identity)
            certificates[certificateKey] = made
            return made
        }
        let deadline = ContinuousClock.now + timeout
        let preferred = HubRouteHistory.current?.preferred(in: endpoints)
        let entrants = Array(Set(endpoints))
        let race = Race(entrants: entrants.count)
        return try await withTaskCancellationHandler {
            return try await withCheckedThrowingContinuation { continuation in
                guard race.start(continuation) else { return }
                // DNS and staggered attempts share the original connection timeout.
                DispatchQueue.global().asyncAfter(deadline: .now() + max(0, timeout / .seconds(1))) { [weak race] in
                    race?.finish(nil, answered: false, expired: true)
                }
                for endpoint in entrants {
                    let history = HubRouteHistory.current
                    let delay = preferred == nil || preferred == endpoint ? 0 : 35
                    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delay)) {
                        guard race.isOpen else { return }
                        let routes = HubAddressRace(endpoint.host)
                        guard routes.count > 0 else { return race.finish(nil, answered: false) }
                        race.expand(to: routes.count)
                        routes.start { address in
                            guard race.isOpen else { return true }
                            let remaining = deadline - ContinuousClock.now
                            guard remaining > .zero else { return true }
                            let milliseconds = Int32(clamping: remaining.components.seconds * 1_000 + remaining.components.attoseconds / 1_000_000_000_000_000)
                            let timer = race.begin(endpoint, history: history)
                            guard race.isOpen else { return true }
                            let pin = Unmanaged.passRetained(Pin(hubKey, trust: identity.peerTrust))
                            defer { pin.release() }
                            var answered: Int32 = 0
                            var error = [CChar](repeating: 0, count: 256)
                            let handle = nq_connect(address, endpoint.port, pem.certificate, pem.key, identity.postQuantumPrivateKey == nil ? 0 : 1, { context, bytes, length in
                                guard let context, let bytes else { return 0 }
                                let pin = Unmanaged<Pin>.fromOpaque(context).takeUnretainedValue()
                                return pin.verify(Array(UnsafeBufferPointer(start: bytes, count: length))) ? 1 : 0
                            }, pin.toOpaque(), milliseconds, &answered, &error, error.count)
                            guard let handle else {
                                race.finish(nil, answered: answered != 0, timer: timer)
                                return false
                            }
                            guard let peer = pin.takeUnretainedValue().verified,
                                  (try? identity.peerTrust.commit(peer.key, postQuantumKey: peer.postQuantumKey)) != nil else {
                                nq_client_close(handle)
                                race.finish(nil, answered: true, timer: timer)
                                return false
                            }
                            race.finish(LinkQUICConnection(handle: handle, endpoint: endpoint, peer: peer, identity: identity),
                                        answered: true, timer: timer)
                            return true
                        }
                    }
                }
            }
        } onCancel: { race.cancel() }
    }
}
#endif
