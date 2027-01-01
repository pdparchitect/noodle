// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public enum AppletConnection {
    public static var providerID: String { AppletBuildIdentity.current.providerID }
    public static var clientIDs: [String] { AppletBuildIdentity.current.clientIDs }
    public static let maxFrame = 32 * 1_048_576
}

// A provider and its clients on one machine: the Mac's signed apps, or Linux accounts the kernel names.
#if os(macOS) || os(Linux)
#if canImport(Darwin)
import Darwin
import Security
#else
import Glibc
#endif

#if os(macOS)
extension AppletConnection {
    public static func socketURL(bundle: Bundle = .main) throws -> URL {
        guard let identity = AppletBuildIdentity.identify(bundle.bundleIdentifier),
              let group = bundle.object(forInfoDictionaryKey: "NoodleAppletGroup") as? String else {
            throw AppletError("Applet integration is not configured in this signed build.")
        }
        try identity.validateGroup(group, team: signingTeam(bundle: bundle))
        guard identity == AppletBuildIdentity.processIdentity else { throw AppletError("Applet environment mismatch.") }
        // A noodlet's own app is signed on this Mac, by no team, so it is in no group: its sandbox
        // lets it reach this one socket by its path instead.
        if identity.noodlet(ofApp: bundle.bundleIdentifier ?? "") != nil, let home = getpwuid(getuid())?.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Library/Group Containers/\(group)/a.sock")
        }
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
    /// Authenticate the kernel's peer audit token, not a claimed PID or JSON identity. `apps` are the
    /// noodlets' own apps Applet made, by the fingerprint of their code.
    static func authenticate(_ fd: Int32, team: String, identifiers: [String], apps: [String: UUID] = [:]) throws -> String {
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
            let text = AppletBuildIdentity.requirement(for: id, team: team)
            if SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess {
                lastStatus = SecCodeCheckValidity(code, [], requirement)
                if lastStatus == errSecSuccess { return id }
            }
        }
        for (fingerprint, noodlet) in apps where !fingerprint.isEmpty && fingerprint.allSatisfy(\.isHexDigit) {
            var requirement: SecRequirement?
            if SecRequirementCreateWithString("cdhash H\"\(fingerprint)\"" as CFString, [], &requirement) == errSecSuccess, let requirement,
               SecCodeCheckValidity(code, [], requirement) == errSecSuccess {
                return AppletBuildIdentity.current.appID(for: noodlet)
            }
        }
        throw AppletError("The peer is not an authorized Noodle application (\(lastStatus)).")
    }
    public static func call(_ request: AppletRequest, socket url: URL, team: String,
                            providerID: String = providerID) async throws -> AppletResponse {
        try await call(request, socket: url) { try authenticate($0, team: team, identifiers: [providerID]) }
    }
    /// Opens a live view of a noodlet session: once Applet agrees, the connection carries its
    /// video down and the viewer's controls up until either side closes it.
    public static func openSurface(_ request: AppletRequest, socket url: URL, team: String,
                                   providerID: String = providerID) async throws -> SurfaceSocket {
        try await openSurface(request, socket: url) { try authenticate($0, team: team, identifiers: [providerID]) }
    }
}

extension AppletConnectionServer {
    public convenience init(socket url: URL, team: String, clientIDs: [String] = AppletConnection.clientIDs,
                            apps: @escaping @Sendable () -> [String: UUID] = { [:] },
                            handler: @escaping @Sendable (AppletRequest, String) async -> AppletResponse,
                            surface: (@Sendable (AppletRequest, String, SurfaceSocket) async -> AppletResponse)? = nil) throws {
        try self.init(socket: url, authenticate: { try AppletConnection.authenticate($0, team: team, identifiers: clientIDs, apps: apps()) },
                      handler: handler, surface: surface)
    }
}
#endif

#if os(Linux)
extension AppletConnection {
    /// Names the account at the other end of `fd` as the kernel saw it connect, when it is one of `users`.
    /// The same check serves both ends: a provider admits its clients, and a client sends nothing to a
    /// socket another account answers.
    public static func authenticatePeer(_ fd: Int32, users: Set<uid_t>) throws -> String {
        guard let account = LocalPeer.account(of: fd) else { throw AppletError("Cannot authenticate the applet connection.") }
        guard users.contains(account) else { throw AppletError("This account may not use the applet provider.") }
        return "uid:\(account)"
    }
}
#endif

private func streamSocket() -> Int32 {
    #if canImport(Darwin)
    socket(AF_UNIX, SOCK_STREAM, 0)
    #else
    socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
}

extension AppletConnection {
    #if canImport(Darwin)
    /// Runs `connect` or `bind` on the connection's address, sized to its path rather than to
    /// `sockaddr_un`: a long home folder name outgrows its 104 bytes, and Darwin takes up to 255.
    static func withAddress(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        let path = Array(url.path.utf8) + [0]
        let offset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
        guard offset + path.count <= SOCK_MAXADDRLEN else { throw AppletError("Applet connection path is too long.") }
        var address = [UInt8](repeating: 0, count: max(offset + path.count, MemoryLayout<sockaddr_un>.size))
        address[0] = UInt8(address.count)
        address[1] = UInt8(AF_UNIX)
        address.replaceSubrange(offset..<offset + path.count, with: path)
        return address.withUnsafeBufferPointer {
            $0.baseAddress!.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(address.count)) }
        }
    }
    #else
    /// Runs `connect` or `bind` on the connection's address. Linux takes no path longer than `sun_path`.
    static func withAddress(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var address = sockaddr_un()
        let path = Array(url.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw AppletError("Applet connection path is too long.") }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
    #endif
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
                let received = recv(fd, buffer.baseAddress!.advanced(by: offset), count - offset, 0)
                if received < 0 && errno == EINTR { continue }
                guard received > 0 else { throw AppletError("Applet disconnected or timed out. Check its state before retrying.") }
                offset += received
            }
        }
        return data
    }
    static func receive(_ fd: Int32) throws -> Data {
        let (data, file) = try receiveHandingOver(fd)
        if let file { close(file) }
        return data
    }
    /// A message, and the file a client attached to it on Linux.
    static func receiveHandingOver(_ fd: Int32) throws -> (Data, Int32?) {
        #if os(Linux)
        guard var (header, file) = LocalPeer.receive(4, from: fd) else {
            throw AppletError("Applet disconnected or timed out. Check its state before retrying.")
        }
        #else
        var header = Data(), file: Int32? = nil
        #endif
        do {
            if header.count < 4 { header += try read(fd, count: 4 - header.count) }
            let count = header.reduce(0) { ($0 << 8) | Int($1) }
            guard count > 0, count <= maxFrame else { throw AppletError("Invalid applet message size.") }
            return (try read(fd, count: count), file)
        } catch {
            if let file { close(file) }
            throw error
        }
    }
    static func send(_ data: Data, _ fd: Int32, attaching file: Int32? = nil) throws {
        guard !data.isEmpty, data.count <= maxFrame else { throw AppletError("Applet response is too large.") }
        var count = UInt32(data.count).bigEndian
        var packet = withUnsafeBytes(of: &count) { Data($0) }
        packet.append(data)
        #if os(Linux)
        var first = 0
        if let file {
            guard let sent = LocalPeer.send(packet, on: fd, attaching: file) else { throw AppletError("Applet connection write failed.") }
            first = sent
        }
        #else
        let first = 0
        #endif
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        // A caller gone mid-answer must not end the provider.
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        try packet.withUnsafeBytes { buffer in
            var offset = first
            while offset < buffer.count {
                #if canImport(Darwin)
                let written = Darwin.send(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, flags)
                #else
                let written = Glibc.send(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, flags)
                #endif
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw AppletError("Applet connection write failed.") }
                offset += written
            }
        }
    }
    /// How long a call waits without hearing from Applet.
    static func patience(for operation: AppletOperation) -> Int { operation.timeout }

    /// Asks the provider at `url`, once `authenticate` accepts whoever answers there. On Linux, `file` goes with the
    /// request, for a provider that runs as another account and could not open it: a bot's noodlet, as noodled
    /// sends it to nappletd.
    public static func call(_ request: AppletRequest, socket url: URL, attaching file: FileHandle? = nil,
                            authenticate: @escaping @Sendable (Int32) throws -> String) async throws -> AppletResponse {
        #if !os(Linux)
        precondition(file == nil, "Only Linux hands a file over.")
        #endif
        try request.validate()
        let response = try await Task.detached(priority: .userInitiated) {
            let fd = streamSocket()
            guard fd >= 0 else { throw AppletError("Cannot open applet connection.") }
            defer { close(fd) }
            configure(fd, seconds: patience(for: request.operation))
            guard try withAddress(url, { connect(fd, $0, $1) }) == 0 else {
                throw AppletError("Applet is unavailable.", unavailable: true)
            }
            _ = try authenticate(fd)
            do { try send(JSONEncoder().encode(request), fd, attaching: file?.fileDescriptor) } catch {
                // The provider can send an error and close before our write. Return that complete
                // reply just as on a successful write. Never infer success from a failed write.
                if let reply = try? JSONDecoder().decode(AppletResponse.self, from: receive(fd)), reply.error != nil {
                    return reply
                }
                throw error
            }
            return try JSONDecoder().decode(AppletResponse.self, from: receive(fd))
        }.value
        withExtendedLifetime(file) {}
        return response
    }

    /// Opens a live view of a noodlet session: once the provider agrees, the connection carries its
    /// video down and the viewer's controls up until either side closes it.
    public static func openSurface(_ request: AppletRequest, socket url: URL,
                                   authenticate: @escaping @Sendable (Int32) throws -> String) async throws -> SurfaceSocket {
        try request.validate()
        return try await Task.detached(priority: .userInitiated) {
            let fd = streamSocket()
            guard fd >= 0 else { throw AppletError("Cannot open applet connection.") }
            do {
                configure(fd, seconds: 30)
                guard try withAddress(url, { connect(fd, $0, $1) }) == 0 else {
                    throw AppletError("Applet is unavailable.", unavailable: true)
                }
                _ = try authenticate(fd)
                try send(JSONEncoder().encode(request), fd)
                let reply = try JSONDecoder().decode(AppletResponse.self, from: receive(fd))
                if let message = reply.error { throw AppletError(message) }
                return SurfaceSocket(fd: fd)
            } catch {
                close(fd)
                throw error
            }
        }.value
    }
}

public final class AppletConnectionServer: @unchecked Sendable {
    private let slots = ConnectionSlots(4)
    private let url: URL
    /// `authenticate` names the caller at the other end of a socket, or refuses it: the Mac checks its signed
    /// apps, Linux the account. `permissions` are the socket's own, wider where another account may connect.
    /// A request that came with a file, as one can on Linux, goes to `handover` with it, and is refused without one.
    public init(socket url: URL, permissions: mode_t = 0o600, authenticate: @escaping @Sendable (Int32) throws -> String,
                handler: @escaping @Sendable (AppletRequest, String) async -> AppletResponse,
                handover: (@Sendable (AppletRequest, String, FileHandle) async -> AppletResponse)? = nil,
                surface: (@Sendable (AppletRequest, String, SurfaceSocket) async -> AppletResponse)? = nil) throws {
        self.url = url
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else {
                throw AppletError("Unsafe applet connection path.")
            }
            let probe = streamSocket()
            guard probe >= 0 else { throw AppletError("Cannot inspect applet connection.") }
            let active = (try? AppletConnection.withAddress(url, { connect(probe, $0, $1) })) == 0
            close(probe)
            guard !active else { throw AppletError("An applet provider is already running.") }
            guard unlink(url.path) == 0 else { throw AppletError("Cannot replace stale applet connection.") }
        }
        let fd = streamSocket()
        guard fd >= 0 else { throw AppletError("Cannot create applet connection.") }
        AppletConnection.configure(fd)
        guard (try? AppletConnection.withAddress(url, { bind(fd, $0, $1) })) == 0,
              chmod(url.path, permissions) == 0, listen(fd, 16) == 0
        else {
            close(fd)
            throw AppletError("Cannot register the applet provider (\(errno)).")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        let slots = self.slots
        source.setEventHandler {
            // With every slot busy the rest wait in the listen backlog, not dropped unanswered.
            guard slots.take() else { return }
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { slots.signal(); return }
            // Darwin inherits the listener's O_NONBLOCK. Each accepted socket is
            // serviced on a worker with bounded I/O timeouts, not the read source.
            // Without this, a slower signature check can race the first payload.
            _ = fcntl(peer, F_SETFL, fcntl(peer, F_GETFL) & ~O_NONBLOCK)
            AppletConnection.configure(peer)
            DispatchQueue.global(qos: .userInitiated).async {
                var attached: FileHandle?
                do {
                    let identity = try authenticate(peer)
                    let (message, file) = try AppletConnection.receiveHandingOver(peer)
                    attached = file.map { FileHandle(fileDescriptor: $0, closeOnDealloc: true) }
                    let request = try AppletRequest.read(message)
                    try request.validate()
                    if let attached {
                        guard let handover else { throw AppletError("This applet provider takes no files.") }
                        Task {
                            let response = await handover(request, identity, attached)
                            try? AppletConnection.send(JSONEncoder().encode(response), peer)
                            close(peer)
                            slots.signal()
                        }
                        return
                    }
                    if request.operation == .surfaceStream {
                        // The answer goes first; then the socket belongs to the live view and
                        // stops counting against the connections served at once.
                        let socket = SurfaceSocket(fd: peer, held: true)
                        Task {
                            let response = await surface?(request, identity, socket)
                                ?? AppletResponse(error: "This applet provider cannot show noodlets live.")
                            socket.start(with: (try? JSONEncoder().encode(response)) ?? Data())
                            if response.error != nil { socket.close() }
                            slots.signal()
                        }
                        return
                    }
                    Task {
                        let response = await handler(request, identity)
                        try? AppletConnection.send(JSONEncoder().encode(response), peer)
                        close(peer)
                        slots.signal()
                    }
                } catch {
                    try? AppletConnection.send(JSONEncoder().encode(AppletResponse(error: error.localizedDescription)), peer)
                    close(peer)
                    slots.signal()
                }
            }
        }
        source.setCancelHandler {
            close(fd)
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
