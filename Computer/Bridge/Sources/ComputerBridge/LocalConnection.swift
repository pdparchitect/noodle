// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// A provider and its clients on one machine: the Mac's signed apps, or Linux accounts the kernel names.
#if canImport(Darwin) || canImport(Glibc)
#if canImport(Darwin)
import Darwin
import Security
#else
import Glibc
#endif
import Foundation
import SurfaceWire

public enum ComputerConnection {
    public static let maxFrame = 4 * 1_048_576
    #if os(macOS)
    public static var providerID: String { ComputerBuildIdentity.current.providerID }
    public static var clientIDs: [String] { ComputerBuildIdentity.current.clientIDs }

    public static func socketURL(bundle: Bundle = .main) throws -> URL {
        if let identity = ComputerBuildIdentity.identify(bundle.bundleIdentifier) {
            let expected = try signingTeam(bundle: bundle) + "." + identity.groupSuffix
            guard bundle.object(forInfoDictionaryKey: "NoodleComputerGroup") as? String == expected else {
                throw ComputerBridgeError("The Computer connection group does not match this app's build identity. Rebuild the matching app pair.")
            }
        }
        guard let group = bundle.object(forInfoDictionaryKey: "NoodleComputerGroup") as? String,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw ComputerBridgeError("Computer integration is not configured in this signed build.")
        }
        return root.appendingPathComponent("c.sock")
    }
    public static func signingTeam(bundle: Bundle = .main) throws -> String {
        guard let team = bundle.object(forInfoDictionaryKey: "NoodleSigningTeam") as? String,
              team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else {
            throw ComputerBridgeError("Computer integration requires a team-signed build.")
        }
        return team
    }
    /// Authenticate the kernel's peer audit token, not a claimed PID or JSON identity.
    static func authenticate(_ fd: Int32, team: String, identifiers: [String]) throws -> String {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else {
            throw ComputerBridgeError("Cannot authenticate the computer connection.")
        }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        let lookup = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data,
            kSecGuestAttributeDynamicCode: true] as CFDictionary, [], &code)
        guard lookup == errSecSuccess,
              let code else { throw ComputerBridgeError("Untrusted computer connection (\(lookup)).") }
        var lastStatus: OSStatus = errSecSuccess
        for id in identifiers {
            guard id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { continue }
            var requirement: SecRequirement?
            let text = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
            if SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess {
                lastStatus = SecCodeCheckValidity(code, [], requirement)
                if lastStatus == errSecSuccess { return id }
            }
        }
        throw ComputerBridgeError("The peer is not an authorized Noodle application (\(lastStatus)).")
    }
    public static func call(_ request: ComputerRequest, socket url: URL, team: String,
                            providerID: String = providerID) async throws -> ComputerResponse {
        try await call(request, socket: url) { try authenticate($0, team: team, identifiers: [providerID]) }
    }
    public static func openSurface(_ request: ComputerRequest, socket url: URL, team: String,
                                   providerID: String = providerID) async throws -> SurfaceSocket {
        try await openSurface(request, socket: url) { try authenticate($0, team: team, identifiers: [providerID]) }
    }
    #endif

    #if os(Linux)
    /// Names the account at the other end of `fd` as the kernel saw it connect, when it is one of `users`.
    /// The same check serves both ends: a provider admits its clients, and a client sends nothing to a
    /// socket another account answers.
    public static func authenticatePeer(_ fd: Int32, users: Set<uid_t>) throws -> String {
        guard let account = LocalPeer.account(of: fd) else { throw ComputerBridgeError("Cannot authenticate the computer connection.") }
        guard users.contains(account) else { throw ComputerBridgeError("This account may not use the computer provider.") }
        return "uid:\(account)"
    }
    #endif

    #if canImport(Darwin)
    /// Runs `connect` or `bind` on the connection's address, sized to its path rather than to
    /// `sockaddr_un`: a long home folder name outgrows its 104 bytes, and Darwin takes up to 255.
    static func withAddress(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        let path = Array(url.path.utf8) + [0], offset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
        guard offset + path.count <= SOCK_MAXADDRLEN else { throw ComputerBridgeError("Computer connection path is too long.") }
        var address = [UInt8](repeating: 0, count: max(offset + path.count, MemoryLayout<sockaddr_un>.size))
        address[0] = UInt8(address.count)
        address[1] = UInt8(AF_UNIX)
        address.replaceSubrange(offset..<offset + path.count, with: path)
        return address.withUnsafeBufferPointer { $0.baseAddress!.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            body($0, socklen_t(address.count))
        } }
    }
    #else
    /// Runs `connect` or `bind` on the connection's address. Linux takes no path longer than `sun_path`.
    static func withAddress(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var address = sockaddr_un()
        let path = Array(url.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ComputerBridgeError("Computer connection path is too long.") }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        } }
    }
    #endif
    /// How long a call waits on the provider. Most answers are quick, and a stalled one frees its slot soon; to make
    /// or update a computer may first download its image, and starting, stopping and moving files take their own time.
    static func patience(for operation: ComputerOperation) -> Int {
        operation.isFileTransfer || [.create, .updateImage, .start, .stop].contains(operation) ? operation.timeout : 30
    }
    static func configure(_ fd: Int32, seconds: Int = 10) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        #if canImport(Darwin)
        var enabled: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        #endif
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    static func read(_ fd: Int32, count: Int) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < count {
                let received = systemRead(fd, buffer.baseAddress!.advanced(by: offset), count - offset)
                if received < 0 && errno == EINTR { continue }
                guard received > 0 else { throw ComputerBridgeError("Computer disconnected or timed out. Check its state before retrying.") }
                offset += received
            }
        }
        return data
    }
    static func receive(_ fd: Int32) throws -> Data { try receiveHandingOver(fd).0 }
    /// A message, and the file a client attached to it, as with a transfer's on Linux.
    static func receiveHandingOver(_ fd: Int32) throws -> (Data, Int32?) {
        #if os(Linux)
        guard var (header, file) = LocalPeer.receive(4, from: fd) else {
            throw ComputerBridgeError("Computer disconnected or timed out. Check its state before retrying.")
        }
        do { if header.count < 4 { header += try read(fd, count: 4 - header.count) } } catch { if let file { close(file) }; throw error }
        #else
        let header = try read(fd, count: 4), file: Int32? = nil
        #endif
        let count = header.reduce(0) { ($0 << 8) | Int($1) }
        do {
            guard count > 0, count <= maxFrame else { throw ComputerBridgeError("Invalid computer message size.") }
            return (try read(fd, count: count), file)
        } catch {
            if let file { _ = close(file) }
            throw error
        }
    }
    static func send(_ data: Data, _ fd: Int32, attaching file: Int32? = nil) throws {
        guard !data.isEmpty, data.count <= maxFrame else { throw ComputerBridgeError("Computer response is too large.") }
        var count = UInt32(data.count).bigEndian
        var packet = withUnsafeBytes(of: &count) { Data($0) }
        packet.append(data)
        #if os(Linux)
        var first = 0
        if let file {
            guard let sent = LocalPeer.send(packet, on: fd, attaching: file) else {
                throw ComputerBridgeError("Computer disconnected or timed out. Check its state before retrying.")
            }
            first = sent
        }
        #else
        let first = 0
        #endif
        try write(packet.dropFirst(first), to: fd)
    }

    /// Writes all of `data` to a socket. One whose other end has gone fails here, rather than ending the program: on
    /// Linux always, on Darwin once the socket has `SO_NOSIGPIPE`.
    public static func write(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = systemWrite(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw ComputerBridgeError("Computer connection write failed.") }
                offset += written
            }
        }
    }
    /// Runs `exchange`, which waits on a socket, on a thread of its own. Swift's own threads, about one a core, serve
    /// everything asynchronous in the app: a few slow calls waiting on those would hold up all of it. A file transfer can also
    /// interrupt the wait by shutting down its socket.
    private static func onOwnThread<T: Sendable>(_ exchange: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { continuation.resume(with: Result { try exchange() }) }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
    /// Asks the provider at `url`, once `authenticate` accepts whoever answers there. On Linux, a file transfer
    /// staged in the caller's own folder `staging` hands its file over on the connection, for a provider that runs
    /// as another account; without `staging` the provider looks in the folder both share.
    public static func call(_ request: ComputerRequest, socket url: URL, staging: URL? = nil,
                            authenticate: @escaping @Sendable (Int32) throws -> String) async throws -> ComputerResponse {
        try request.validate()
        let transfer = request.operation.isFileTransfer ? TransferSocket() : nil
        return try await withTaskCancellationHandler {
            try await onOwnThread {
                let fd = streamSocket()
                guard fd >= 0 else { throw ComputerBridgeError("Cannot open computer connection.") }
                defer { closeSocket(fd) }
                configure(fd, seconds: patience(for: request.operation))
                guard try withAddress(url, { connectSocket(fd, $0, $1) }) == 0 else {
                    throw ComputerBridgeError("Computer is unavailable.", unavailable: true)
                }
                _ = try authenticate(fd)
                try transfer?.attach(fd)
                defer { transfer?.detach() }
                #if os(Linux)
                let file = try handover(for: request, staging: staging)
                #else
                let file: Int32? = nil
                #endif
                defer { if let file { _ = close(file) } }
                do { try send(JSONEncoder().encode(request), fd, attaching: file) }
                catch {
                    if let reply = try? JSONDecoder().decode(ComputerResponse.self, from: receive(fd)), let message = reply.error {
                        throw ComputerBridgeError(message)
                    }
                    throw error
                }
                return try JSONDecoder().decode(ComputerResponse.self, from: receive(fd)).checked()
            }
        } onCancel: { transfer?.cancel() }
    }

    /// Opens a live view of a computer: once it agrees, the connection carries its video down and
    /// the viewer's controls up until either side closes it.
    public static func openSurface(_ request: ComputerRequest, socket url: URL,
                                   authenticate: @escaping @Sendable (Int32) throws -> String) async throws -> SurfaceSocket {
        try request.validate()
        return try await onOwnThread {
            let fd = streamSocket()
            guard fd >= 0 else { throw ComputerBridgeError("Cannot open computer connection.") }
            do {
                // A stopped computer starts first.
                configure(fd, seconds: ComputerOperation.start.timeout)
                guard try withAddress(url, { connectSocket(fd, $0, $1) }) == 0 else {
                    throw ComputerBridgeError("Computer is unavailable.", unavailable: true)
                }
                _ = try authenticate(fd)
                try send(JSONEncoder().encode(request), fd)
                _ = try JSONDecoder().decode(ComputerResponse.self, from: receive(fd)).checked()
                return SurfaceSocket(fd: fd)
            } catch {
                closeSocket(fd)
                throw error
            }
        }
    }
}

public final class ComputerConnectionServer: @unchecked Sendable {
    private var source: DispatchSourceRead?
    private let permits = DispatchSemaphore(value: 16)
    private let url: URL
    #if os(macOS)
    public convenience init(socket url: URL, team: String, clientIDs: [String] = ComputerConnection.clientIDs,
                            handler: @escaping @Sendable (ComputerRequest, String) async -> ComputerResponse,
                            surface: (@Sendable (ComputerRequest, String, SurfaceSocket) async -> ComputerResponse)? = nil) throws {
        try self.init(socket: url, authenticate: { try ComputerConnection.authenticate($0, team: team, identifiers: clientIDs) },
                      handler: handler, surface: surface)
    }
    #endif
    /// `authenticate` names the caller at the other end of a socket, or refuses it: the Mac checks its signed
    /// apps, Linux the account. `permissions` are the socket's own, wider where a group of accounts may connect.
    /// `transfers` is the provider's own staging folder, where a file a client hands over with its transfer is put
    /// for `handler` to find, on Linux.
    public init(socket url: URL, permissions: mode_t = 0o600, transfers: URL? = nil,
                authenticate: @escaping @Sendable (Int32) throws -> String,
                handler: @escaping @Sendable (ComputerRequest, String) async -> ComputerResponse,
                surface: (@Sendable (ComputerRequest, String, SurfaceSocket) async -> ComputerResponse)? = nil) throws {
        self.url = url
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else {
                throw ComputerBridgeError("Unsafe computer connection path.")
            }
            let probe = streamSocket()
            guard probe >= 0 else { throw ComputerBridgeError("Cannot inspect computer connection.") }
            let active = (try? ComputerConnection.withAddress(url, { connectSocket(probe, $0, $1) })) == 0
            closeSocket(probe)
            guard !active else { throw ComputerBridgeError("A computer provider is already running.") }
            guard unlink(url.path) == 0 else { throw ComputerBridgeError("Cannot replace stale computer connection.") }
        }
        let fd = streamSocket()
        guard fd >= 0 else { throw ComputerBridgeError("Cannot create computer connection.") }
        ComputerConnection.configure(fd)
        guard (try? ComputerConnection.withAddress(url, { bindSocket(fd, $0, $1) })) == 0,
              chmod(url.path, permissions) == 0, listenSocket(fd, 16) == 0 else {
            closeSocket(fd)
            throw ComputerBridgeError("Cannot register the computer provider (\(errno)).")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        let permits = self.permits
        source.setEventHandler {
            let peer = acceptSocket(fd)
            guard peer >= 0 else { return }
            guard permits.wait(timeout: .now()) == .success else { closeSocket(peer); return }
            // Darwin inherits the listener's O_NONBLOCK. Each accepted socket is
            // serviced on a worker with bounded I/O timeouts, not the read source.
            // Without this, a slower signature check can race the first payload.
            _ = fcntl(peer, F_SETFL, fcntl(peer, F_GETFL) & ~O_NONBLOCK)
            ComputerConnection.configure(peer)
            DispatchQueue.global(qos: .userInitiated).async {
                // The limit covers only checking the caller and reading its request, which hold this
                // thread; the work then waits without one, however long a computer takes to answer.
                let identity: String, request: ComputerRequest
                var file: Int32?
                do {
                    identity = try authenticate(peer)
                    let message: Data
                    (message, file) = try ComputerConnection.receiveHandingOver(peer)
                    request = try ComputerRequest.read(message)
                    try request.validate()
                } catch {
                    if let file { _ = close(file) }
                    try? ComputerConnection.send(JSONEncoder().encode(ComputerResponse(error: error.localizedDescription)), peer)
                    closeSocket(peer); permits.signal()
                    return
                }
                permits.signal()
                if request.operation == .surfaceStream || request.operation == .terminalStream {
                    if let file { _ = close(file) }
                    // The answer goes first; then the socket belongs to the live view or the terminal.
                    let socket = SurfaceSocket(fd: peer, held: true)
                    Task {
                        let response = await surface?(request, identity, socket)
                            ?? ComputerResponse(error: "This computer cannot be shown live.")
                        socket.start(with: (try? JSONEncoder().encode(response)) ?? Data())
                        if response.error != nil { socket.close() }
                    }
                    return
                }
                let reply = PendingReply(peer)
                let work = Task {
                    #if os(Linux)
                    let response = await ComputerConnection.answer(request, file: file, transfers: transfers) { await handler(request, identity) }
                    #else
                    let response = await handler(request, identity)
                    #endif
                    reply.finish((try? JSONEncoder().encode(response)) ?? Data())
                }
                if request.operation.isFileTransfer { reply.cancelOnDisconnect(work) }
            }
        }
        source.setCancelHandler { closeSocket(fd); unlink(url.path) }
        self.source = source
        source.resume()
    }
    deinit { source?.cancel() }
}

/// The worker owns the descriptor. Interrupt its read without ever closing a reused descriptor.
private final class TransferSocket: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: Int32?
    private var cancelled = false

    func attach(_ fd: Int32) throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            socket = fd
        }
    }

    func detach() { lock.withLock { socket = nil } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let socket { _ = shutdown(socket, Int32(SHUT_RDWR)) }
        }
    }
}

/// A request being answered. Its caller sends nothing more while it waits, so anything on the socket
/// means it gave up; the connection is then closed even if a stuck computer never answers.
private final class PendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var transfer: Task<Void, Never>?
    private let peer: Int32
    private let watch: DispatchSourceRead
    init(_ peer: Int32) {
        self.peer = peer
        watch = DispatchSource.makeReadSource(fileDescriptor: peer, queue: .global(qos: .utility))
        watch.setCancelHandler { closeSocket(peer) }
        // Holds the reply until cancelled, which releases this handler.
        watch.setEventHandler { self.finish(nil) }
        watch.resume()
    }
    func cancelOnDisconnect(_ work: Task<Void, Never>) {
        lock.lock()
        if done { lock.unlock(); work.cancel(); return }
        transfer = work
        lock.unlock()
    }

    func finish(_ answer: Data?) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        let work = transfer
        transfer = nil
        done = true
        lock.unlock()
        if answer == nil { work?.cancel() }
        if let answer { try? ComputerConnection.send(answer, peer) }
        watch.cancel()
    }
}

// The system's socket calls by names of their own: inside `ComputerConnection` its `read` and `send` hide them.
private func streamSocket() -> Int32 {
    #if canImport(Darwin)
    socket(AF_UNIX, SOCK_STREAM, 0)
    #else
    socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
}
private func connectSocket(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 { connect(fd, address, length) }
private func bindSocket(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 { bind(fd, address, length) }
private func listenSocket(_ fd: Int32, _ backlog: Int32) -> Int32 { listen(fd, backlog) }
private func acceptSocket(_ fd: Int32) -> Int32 { accept(fd, nil, nil) }
private func closeSocket(_ fd: Int32) { _ = close(fd) }
private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { read(fd, buffer, count) }
/// Writing to a caller that has gone fails instead of raising SIGPIPE: Darwin's socket says so once,
/// Linux on every send.
private func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    write(fd, buffer, count)
    #else
    send(fd, buffer, count, Int32(MSG_NOSIGNAL))
    #endif
}
#endif
