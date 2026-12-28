// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// The companion apps run on a Mac.
#if os(macOS)
import Darwin
import Foundation
import Security

public enum BrowserConnection {
    public static var providerID: String { BrowserBuildIdentity.current.providerID }
    public static var clientIDs: [String] { BrowserBuildIdentity.current.clientIDs }
    public static let maxFrame = 32 * 1_048_576

    public static func socketURL(bundle: Bundle = .main) throws -> URL {
        guard let identity = BrowserBuildIdentity.identify(bundle.bundleIdentifier),
              let group = bundle.object(forInfoDictionaryKey: "NoodleBrowserGroup") as? String else {
            throw BrowserError("Browser integration is not configured in this signed build.")
        }
        try identity.validateGroup(group, team: signingTeam(bundle: bundle))
        guard identity == BrowserBuildIdentity.processIdentity else { throw BrowserError("Browser environment mismatch.") }
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw BrowserError("The Browser connection container is unavailable.")
        }
        return root.appendingPathComponent("b.sock")
    }
    public static func signingTeam(bundle: Bundle = .main) throws -> String {
        guard let team = bundle.object(forInfoDictionaryKey: "NoodleSigningTeam") as? String,
            team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) })
        else {
            throw BrowserError("Browser integration requires a team-signed build.")
        }
        return team
    }
    /// Runs `connect` or `bind` on the connection's address, sized to its path rather than to
    /// `sockaddr_un`: a long home folder name outgrows its 104 bytes, and Darwin takes up to 255.
    static func withAddress(
        _ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) throws -> Int32 {
        let path = Array(url.path.utf8) + [0]
        let offset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
        guard offset + path.count <= SOCK_MAXADDRLEN else {
            throw BrowserError("Browser connection path is too long.")
        }
        var address = [UInt8](
            repeating: 0, count: max(offset + path.count, MemoryLayout<sockaddr_un>.size))
        address[0] = UInt8(address.count)
        address[1] = UInt8(AF_UNIX)
        address.replaceSubrange(offset..<offset + path.count, with: path)
        return address.withUnsafeBufferPointer {
            $0.baseAddress!.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(address.count))
            }
        }
    }
    static func configure(_ fd: Int32, seconds: Int = 10) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var enabled: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    /// Authenticate the kernel's peer audit token, not a claimed PID or JSON identity.
    static func authenticate(_ fd: Int32, team: String, identifiers: [String]) throws -> String {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else {
            throw BrowserError("Cannot authenticate the browser connection.")
        }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        let lookup = SecCodeCopyGuestWithAttributes(
            nil,
            [
                kSecGuestAttributeAudit: data,
                kSecGuestAttributeDynamicCode: true,
            ] as CFDictionary, [], &code)
        guard lookup == errSecSuccess,
            let code
        else { throw BrowserError("Untrusted browser connection (\(lookup)).") }
        var lastStatus: OSStatus = errSecSuccess
        for id in identifiers {
            guard
                id.allSatisfy({
                    $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-")
                })
            else { continue }
            var requirement: SecRequirement?
            let text =
                "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
            if SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess {
                lastStatus = SecCodeCheckValidity(code, [], requirement)
                if lastStatus == errSecSuccess { return id }
            }
        }
        throw BrowserError("The peer is not an authorized Noodle application (\(lastStatus)).")
    }
    static func read(_ fd: Int32, count: Int) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < count {
                let received = Darwin.read(
                    fd, buffer.baseAddress!.advanced(by: offset), count - offset)
                if received < 0 && errno == EINTR { continue }
                guard received > 0 else {
                    throw BrowserError(
                        "Browser disconnected or timed out. Check its state before retrying.")
                }
                offset += received
            }
        }
        return data
    }
    static func receive(_ fd: Int32) throws -> Data {
        let header = try read(fd, count: 4)
        let count = header.reduce(0) { ($0 << 8) | Int($1) }
        guard count > 0, count <= maxFrame else {
            throw BrowserError("Invalid browser message size.")
        }
        return try read(fd, count: count)
    }
    static func send(_ data: Data, _ fd: Int32) throws {
        guard !data.isEmpty, data.count <= maxFrame else {
            throw BrowserError("Browser response is too large.")
        }
        var count = UInt32(data.count).bigEndian
        var packet = withUnsafeBytes(of: &count) { Data($0) }
        packet.append(data)
        try packet.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(
                    fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw BrowserError("Browser connection write failed.") }
                offset += written
            }
        }
    }
    public static func call(
        _ request: BrowserRequest, socket url: URL, team: String,
        providerID: String = providerID
    ) async throws -> BrowserResponse {
        try request.validate()
        return try await Task.detached(priority: .userInitiated) {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw BrowserError("Cannot open browser connection.") }
            defer { Darwin.close(fd) }
            configure(fd, seconds: request.operation.timeout)
            guard try withAddress(url, { Darwin.connect(fd, $0, $1) }) == 0 else {
                throw BrowserError("Browser is unavailable.", unavailable: true)
            }
            _ = try authenticate(fd, team: team, identifiers: [providerID])
            do { try send(JSONEncoder().encode(request), fd) } catch {
                if let reply = try? JSONDecoder().decode(BrowserResponse.self, from: receive(fd)),
                    let message = reply.error
                {
                    throw BrowserError(message)
                }
                throw error
            }
            return try JSONDecoder().decode(BrowserResponse.self, from: receive(fd))
        }.value
    }

    /// Opens a live view of a tab: once the browser agrees, the connection carries its video down
    /// and the viewer's controls up until either side closes it.
    public static func openSurface(
        _ request: BrowserRequest, socket url: URL, team: String,
        providerID: String = providerID
    ) async throws -> SurfaceSocket {
        try request.validate()
        return try await Task.detached(priority: .userInitiated) {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw BrowserError("Cannot open browser connection.") }
            do {
                configure(fd, seconds: request.operation.timeout)
                guard try withAddress(url, { Darwin.connect(fd, $0, $1) }) == 0 else {
                    throw BrowserError("Browser is unavailable.", unavailable: true)
                }
                _ = try authenticate(fd, team: team, identifiers: [providerID])
                try send(JSONEncoder().encode(request), fd)
                let reply = try JSONDecoder().decode(BrowserResponse.self, from: receive(fd))
                if let message = reply.error { throw BrowserError(message) }
                return SurfaceSocket(fd: fd)
            } catch {
                Darwin.close(fd)
                throw error
            }
        }.value
    }
}

public final class BrowserConnectionServer: @unchecked Sendable {
    private var source: DispatchSourceRead?
    private let permits = DispatchSemaphore(value: 4)
    private let url: URL
    public convenience init(
        socket url: URL, team: String, clientIDs: [String] = BrowserConnection.clientIDs,
        handler: @escaping @Sendable (BrowserRequest, String) async -> BrowserResponse,
        surface: (@Sendable (BrowserRequest, String, SurfaceSocket) async -> BrowserResponse)? = nil
    ) throws {
        try self.init(
            socket: url, authenticate: { try BrowserConnection.authenticate($0, team: team, identifiers: clientIDs) },
            handler: handler, surface: surface)
    }
    /// `authenticate` names the app at the other end of a socket, so tests can stand in for a signed one.
    init(
        socket url: URL, authenticate: @escaping @Sendable (Int32) throws -> String,
        handler: @escaping @Sendable (BrowserRequest, String) async -> BrowserResponse,
        surface: (@Sendable (BrowserRequest, String, SurfaceSocket) async -> BrowserResponse)? = nil
    ) throws {
        self.url = url
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else {
                throw BrowserError("Unsafe browser connection path.")
            }
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            guard probe >= 0 else { throw BrowserError("Cannot inspect browser connection.") }
            let active =
                (try? BrowserConnection.withAddress(url, { Darwin.connect(probe, $0, $1) })) == 0
            Darwin.close(probe)
            guard !active else { throw BrowserError("A browser provider is already running.") }
            guard unlink(url.path) == 0 else {
                throw BrowserError("Cannot replace stale browser connection.")
            }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BrowserError("Cannot create browser connection.") }
        BrowserConnection.configure(fd)
        guard (try? BrowserConnection.withAddress(url, { Darwin.bind(fd, $0, $1) })) == 0,
            chmod(url.path, 0o600) == 0, Darwin.listen(fd, 16) == 0
        else {
            Darwin.close(fd)
            throw BrowserError("Cannot register the browser provider (\(errno)).")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(
            fileDescriptor: fd, queue: .global(qos: .userInitiated))
        let permits = self.permits
        source.setEventHandler {
            let peer = Darwin.accept(fd, nil, nil)
            guard peer >= 0 else { return }
            guard permits.wait(timeout: .now()) == .success else {
                Darwin.close(peer)
                return
            }
            // Darwin inherits the listener's O_NONBLOCK. Each accepted socket is
            // serviced on a worker with bounded I/O timeouts, not the read source.
            // Without this, a slower signature check can race the first payload.
            _ = fcntl(peer, F_SETFL, fcntl(peer, F_GETFL) & ~O_NONBLOCK)
            BrowserConnection.configure(peer)
            DispatchQueue.global(qos: .userInitiated).async {
                // The limit covers only checking the caller and reading its request, which hold this
                // thread; the work then waits without one, however long a page takes to answer.
                let identity: String, request: BrowserRequest
                do {
                    identity = try authenticate(peer)
                    request = try BrowserRequest.read(BrowserConnection.receive(peer))
                    try request.validate()
                } catch {
                    try? BrowserConnection.send(
                        JSONEncoder().encode(BrowserResponse(error: error.localizedDescription)),
                        peer)
                    Darwin.close(peer)
                    permits.signal()
                    return
                }
                permits.signal()
                if request.operation == .surfaceStream {
                    // The answer goes first; then the socket belongs to the live view.
                    let socket = SurfaceSocket(fd: peer, held: true)
                    Task {
                        let response = await surface?(request, identity, socket)
                            ?? BrowserResponse(error: "This browser cannot show tabs live.")
                        let answer = (try? JSONEncoder().encode(response)) ?? Data()
                        socket.start(with: answer)
                        if response.error != nil { socket.close() }
                    }
                    return
                }
                let reply = PendingReply(peer)
                Task {
                    let response = await handler(request, identity)
                    reply.finish((try? JSONEncoder().encode(response)) ?? Data())
                }
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
            unlink(url.path)
        }
        self.source = source
        source.resume()
    }
    deinit { source?.cancel() }
}

/// A request being answered. Its caller sends nothing more while it waits, so anything on the socket
/// means it gave up; the connection is then closed even if a stuck page never answers.
private final class PendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let peer: Int32
    private let watch: DispatchSourceRead
    init(_ peer: Int32) {
        self.peer = peer
        watch = DispatchSource.makeReadSource(fileDescriptor: peer, queue: .global(qos: .utility))
        watch.setCancelHandler { Darwin.close(peer) }
        // Holds the reply until cancelled, which releases this handler.
        watch.setEventHandler { self.finish(nil) }
        watch.resume()
    }
    func finish(_ answer: Data?) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        if let answer { try? BrowserConnection.send(answer, peer) }
        watch.cancel()
    }
}
#endif
