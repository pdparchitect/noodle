// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public enum AppletConnection {
    public static var providerID: String { AppletBuildIdentity.current.providerID }
    public static var clientIDs: [String] { AppletBuildIdentity.current.clientIDs }
    public static let maxFrame = 32 * 1_048_576
}

// The companion apps run on a Mac.
#if os(macOS)
import Darwin
import Security

extension AppletConnection {
    public static func socketURL(bundle: Bundle = .main) throws -> URL {
        guard let identity = AppletBuildIdentity.identify(bundle.bundleIdentifier),
              let group = bundle.object(forInfoDictionaryKey: "NoodleAppletGroup") as? String else {
            throw AppletError("Applet integration is not configured in this signed build.")
        }
        try identity.validateGroup(group, team: signingTeam(bundle: bundle))
        guard identity == AppletBuildIdentity.processIdentity else { throw AppletError("Applet environment mismatch.") }
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw AppletError("The Applet connection container is unavailable.")
        }
        return root.appendingPathComponent("a.sock")
    }
    public static func signingTeam(bundle: Bundle = .main) throws -> String {
        guard let team = bundle.object(forInfoDictionaryKey: "NoodleSigningTeam") as? String,
            team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) })
        else {
            throw AppletError("Applet integration requires a team-signed build.")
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
            throw AppletError("Applet connection path is too long.")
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
            throw AppletError("Cannot authenticate the applet connection.")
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
        else { throw AppletError("Untrusted applet connection (\(lookup)).") }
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
        throw AppletError("The peer is not an authorized Noodle application (\(lastStatus)).")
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
                    throw AppletError(
                        "Applet disconnected or timed out. Check its state before retrying.")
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
            throw AppletError("Invalid applet message size.")
        }
        return try read(fd, count: count)
    }
    static func send(_ data: Data, _ fd: Int32) throws {
        guard !data.isEmpty, data.count <= maxFrame else {
            throw AppletError("Applet response is too large.")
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
                guard written > 0 else { throw AppletError("Applet connection write failed.") }
                offset += written
            }
        }
    }
    /// How long a call waits without hearing from Applet.
    static func patience(for operation: AppletOperation) -> Int { operation.timeout }
    public static func call(
        _ request: AppletRequest, socket url: URL, team: String,
        providerID: String = providerID
    ) async throws -> AppletResponse {
        try request.validate()
        return try await Task.detached(priority: .userInitiated) {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw AppletError("Cannot open applet connection.") }
            defer { Darwin.close(fd) }
            configure(fd, seconds: patience(for: request.operation))
            guard try withAddress(url, { Darwin.connect(fd, $0, $1) }) == 0 else {
                throw AppletError("Applet is unavailable.", unavailable: true)
            }
            _ = try authenticate(fd, team: team, identifiers: [providerID])
            do { try send(JSONEncoder().encode(request), fd) } catch {
                if let reply = try? JSONDecoder().decode(AppletResponse.self, from: receive(fd)),
                    let message = reply.error
                {
                    throw AppletError(message)
                }
                throw error
            }
            return try JSONDecoder().decode(AppletResponse.self, from: receive(fd))
        }.value
    }

    /// Opens a live view of a noodlet session: once Applet agrees, the connection carries its
    /// video down and the viewer's controls up until either side closes it.
    public static func openSurface(
        _ request: AppletRequest, socket url: URL, team: String,
        providerID: String = providerID
    ) async throws -> SurfaceSocket {
        try request.validate()
        return try await Task.detached(priority: .userInitiated) {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw AppletError("Cannot open applet connection.") }
            do {
                configure(fd, seconds: 30)
                guard try withAddress(url, { Darwin.connect(fd, $0, $1) }) == 0 else {
                    throw AppletError("Applet is unavailable.", unavailable: true)
                }
                _ = try authenticate(fd, team: team, identifiers: [providerID])
                try send(JSONEncoder().encode(request), fd)
                let reply = try JSONDecoder().decode(AppletResponse.self, from: receive(fd))
                if let message = reply.error { throw AppletError(message) }
                return SurfaceSocket(fd: fd)
            } catch {
                Darwin.close(fd)
                throw error
            }
        }.value
    }
}

public final class AppletConnectionServer: @unchecked Sendable {
    private let slots = ConnectionSlots(4)
    private let url: URL
    public init(
        socket url: URL, team: String, clientIDs: [String] = AppletConnection.clientIDs,
        handler: @escaping @Sendable (AppletRequest, String) async -> AppletResponse,
        surface: (@Sendable (AppletRequest, String, SurfaceSocket) async -> AppletResponse)? = nil
    ) throws {
        self.url = url
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else {
                throw AppletError("Unsafe applet connection path.")
            }
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            guard probe >= 0 else { throw AppletError("Cannot inspect applet connection.") }
            let active =
                (try? AppletConnection.withAddress(url, { Darwin.connect(probe, $0, $1) })) == 0
            Darwin.close(probe)
            guard !active else { throw AppletError("A applet provider is already running.") }
            guard unlink(url.path) == 0 else {
                throw AppletError("Cannot replace stale applet connection.")
            }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AppletError("Cannot create applet connection.") }
        AppletConnection.configure(fd)
        guard (try? AppletConnection.withAddress(url, { Darwin.bind(fd, $0, $1) })) == 0,
            chmod(url.path, 0o600) == 0, Darwin.listen(fd, 16) == 0
        else {
            Darwin.close(fd)
            throw AppletError("Cannot register the applet provider (\(errno)).")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(
            fileDescriptor: fd, queue: .global(qos: .userInitiated))
        let slots = self.slots
        source.setEventHandler {
            // With every slot busy the rest wait in the listen backlog, not dropped unanswered.
            guard slots.take() else { return }
            let peer = Darwin.accept(fd, nil, nil)
            guard peer >= 0 else { slots.signal(); return }
            // Darwin inherits the listener's O_NONBLOCK. Each accepted socket is
            // serviced on a worker with bounded I/O timeouts, not the read source.
            // Without this, a slower signature check can race the first payload.
            _ = fcntl(peer, F_SETFL, fcntl(peer, F_GETFL) & ~O_NONBLOCK)
            AppletConnection.configure(peer)
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let identity = try AppletConnection.authenticate(
                        peer, team: team, identifiers: clientIDs)
                    let request = try AppletRequest.read(AppletConnection.receive(peer))
                    try request.validate()
                    if request.operation == .surfaceStream {
                        // The answer goes first; then the socket belongs to the live view and
                        // stops counting against the connections served at once.
                        let socket = SurfaceSocket(fd: peer, held: true)
                        Task {
                            let response = await surface?(request, identity, socket)
                                ?? AppletResponse(error: "Noodle Applet cannot show noodlets live.")
                            socket.start(with: (try? JSONEncoder().encode(response)) ?? Data())
                            if response.error != nil { socket.close() }
                            slots.signal()
                        }
                        return
                    }
                    Task {
                        let response = await handler(request, identity)
                        try? AppletConnection.send(JSONEncoder().encode(response), peer)
                        Darwin.close(peer)
                        slots.signal()
                    }
                } catch {
                    try? AppletConnection.send(
                        JSONEncoder().encode(AppletResponse(error: error.localizedDescription)),
                        peer)
                    Darwin.close(peer)
                    slots.signal()
                }
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
            unlink(url.path)
        }
        slots.source = source
        source.resume()
    }
    deinit { slots.cancel() }
}

/// Connections served at once. While none is free the listener stops accepting.
private final class ConnectionSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int
    private var paused = false
    var source: DispatchSourceRead?
    init(_ count: Int) { free = count }
    func take() -> Bool {
        lock.withLock {
            if free > 0 { free -= 1; return true }
            if !paused { paused = true; source?.suspend() }
            return false
        }
    }
    func signal() {
        lock.withLock {
            free += 1
            if paused { paused = false; source?.resume() }
        }
    }
    func cancel() {
        lock.withLock {
            // Releasing a suspended source traps.
            if paused { paused = false; source?.resume() }
            source?.cancel()
        }
    }
}
#endif
