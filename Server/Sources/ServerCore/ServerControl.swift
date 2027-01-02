// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
import WinSDK
#endif
import Foundation
import HubCore
import HubWire
import NoodleCore
#if !os(Windows)
import SurfaceWire
#endif

/// What the server's own account asks the running server for, such as an invitation, which lives only in
/// its memory. The socket is where the file says, and only that account and root are answered, as the kernel says
/// who connected. On Windows it is a named pipe named after that socket's path, which only that account may open.
@MainActor public final class ServerControl {
    /// One thing to ask: an invitation, or something about the computers the server lends.
    private struct Request: Codable {
        /// An admin action, answered as the Hub's Settings would answer it.
        var admin: HubAdminCommand?
        var computers: ComputersRequest?
        /// Asks for every login the file names, with its usage.
        var harnesses: Bool?
        /// Says someone just signed in to this login, written as in the file.
        var signedIn: String?
        /// Asks whose bots would stop if the server started again with this text as its file: the admin may read a file that the
        /// server's account cannot.
        var stopping: String?
    }
    private struct ComputersRequest: Codable {
        enum Action: String, Codable { case list, lend, `return` }
        var action: Action
        var computer: String?
        var to: String?
    }
    private struct Reply: Codable {
        var link: String?
        var error: String?
        var computers: [Computer]?
        var message: String?
        var logins: [ServerLoginStatus]?
        var answer: HubAdminAnswer?
    }

    /// A computer as noodlectl lists it: whose it is on this Hub, if anyone's.
    public struct Computer: Codable, Sendable {
        public var id: Foundation.UUID
        public var name: String
        public var kind: String
        public var state: String
        public var owner: String?
    }

    private let hub: ServerHub
    private let path: String
    #if os(Windows)
    private var listening: Thread?
    private nonisolated(unsafe) var stopped = false
    #else
    private var source: (any DispatchSourceRead)?
    private var boundSocket: stat?
    #endif

    /// Serves at `socket`, where the file says, as ncomputerd serves at its own.
    public init(hub: ServerHub, socket: URL) {
        self.hub = hub
        path = socket.path
    }

    #if !os(Windows)
    /// Whom the server answers, whoever reached the socket: its own account and root. Where the socket is then
    /// decides nothing, so it can be anywhere the file says.
    nonisolated static func answers(peer: uid_t) -> Bool { peer == geteuid() || peer == 0 }

    /// Whether noodlectl, as this account, may ask the server answering as `server` at `socket`: its own account or
    /// root, or for root, the account the socket belongs to.
    nonisolated static func trusts(server: uid_t, at socket: URL) -> Bool {
        if answers(peer: server) { return true }
        guard geteuid() == 0, let owner = (try? FileManager.default.attributesOfItem(atPath: socket.path))?[.ownerAccountID] as? NSNumber else { return false }
        return owner.uint32Value == server
    }

    /// The account at the other end of `client`, as the kernel says; nil when it cannot say.
    private nonisolated static func peer(of client: Int32) -> uid_t? { LocalPeer.account(of: client) }
    #endif

    private func answer(_ request: Request) async -> Reply {
        if let command = request.admin {
            // The server's admin acts as the Hub itself, and the activity log and journal say so.
            let previous = hub.access.actor
            hub.access.actLocally(as: .serverAdmin)
            defer { hub.access.actLocally(as: previous) }
            do {
                let answer = try await HubAdministration(hub.link, as: .hub).perform(command)
                if let message = answer.message { print("noodlectl: \(message)") }
                return Reply(answer: answer)
            } catch {
                print("noodlectl: refused: \(error.localizedDescription)")
                return Reply(error: error.localizedDescription)
            }
        }
        if let asked = request.computers { return await answer(asked) }
        if let written = request.signedIn {
            guard let login = ServerAdminCommands.target([written]) else { return Reply(error: "There is no login called \(written).") }
            do { try hub.signedIn(login) } catch { return Reply(error: error.localizedDescription) }
            return Reply(message: "Bots waiting on \(written) start again.")
        }
        if let text = request.stopping {
            do {
                let stopping = try ServerAccess.stopping(with: ServerConfiguration(yaml: text), bots: hub.bots,
                                                     access: hub.access, profiles: hub.repository.harnessProfiles)
                return Reply(message: stopping.map { "\($0.person): \($0.bots.joined(separator: ", "))" }.joined(separator: "\n"))
            } catch { return Reply(error: error.localizedDescription) }
        }
        if request.harnesses == true {
            let runtime = hub.runtime
            do {
                return Reply(logins: try await ServerHarnesses.statuses(
                    configuration: hub.configuration,
                    logins: ServerLogins(configuration: hub.configuration, profiles: HarnessProfileStore(root: hub.configuration.data)),
                    returns: { runtime.usageReturns($0, profile: $1) },
                    reported: { runtime.subscriptionUsage.usage($0, profile: $1)?.current(at: Date()) ?? [] }))
            } catch { return Reply(error: error.localizedDescription) }
        }
        return Reply(error: "noodled did not understand the request.")
    }

    /// Someone to lend to, named as the admin's other commands name people.
    private func user(_ typed: String) throws -> HubUser {
        try HubAdministration(hub.link, as: .hub).person(typed)
    }

    private func answer(_ request: ComputersRequest) async -> Reply {
        #if os(Linux)
        guard let computers = hub.computers else {
            return Reply(error: "This server lends no computers: noodled.yaml has no computers section.")
        }
        do {
            switch request.action {
            case .list:
                return Reply(computers: try await computers.everyComputer().map {
                    Computer(id: $0.computer.id, name: $0.computer.name, kind: $0.computer.kind, state: $0.computer.state, owner: $0.owner?.name)
                })
            case .lend:
                guard let name = request.computer, let to = request.to else { return Reply(error: "Name the computer and who it is for.") }
                let user = try user(to)
                let lent = try await computers.lend(name, to: user)
                return Reply(message: "\(lent.name) is \(user.name)'s now; their bots can be given it.")
            case .return:
                guard let name = request.computer else { return Reply(error: "Name the computer.") }
                let taken = try await computers.takeBack(name)
                return Reply(message: "\(taken.name) is nobody's now; Noodle Computer keeps it.")
            }
        } catch { return Reply(error: error.localizedDescription) }
        #else
        return Reply(error: "Noodle Server lends computers on Linux only, from Noodle Computer on the same machine.")
        #endif
    }

    #if !os(Windows)
    private func removeSocket(matching previous: stat) throws {
        var current = stat()
        guard lstat(path, &current) == 0, current.st_mode & S_IFMT == S_IFSOCK,
              current.st_dev == previous.st_dev, current.st_ino == previous.st_ino,
              unlink(path) == 0 else { throw ServerControlError("Could not remove the original socket at \(path).") }
    }

    public func start() throws {
        var address = try Self.address(path)
        // Its folder, made for noodled alone where nobody made it, as a person's runtime folder or systemd's are.
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                 withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var item = stat()
        if lstat(path, &item) == 0 {
            guard item.st_mode & S_IFMT == S_IFSOCK, item.st_uid == geteuid() else {
                throw ServerControlError("noodled cannot replace the existing item at \(path).")
            }
            do {
                let running = try Self.connect(path)
                close(running)
                throw ServerControlError("noodled is already running, answering at \(path).")
            } catch let error as POSIXError where error.code == .ECONNREFUSED {
                try removeSocket(matching: item)
            }
        }
        let descriptor = try Self.socket()
        let previous = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(previous)
        guard bound == 0, lstat(path, &item) == 0, listen(descriptor, 8) == 0 else {
            let reason = String(cString: strerror(errno))
            close(descriptor)
            throw ServerControlError("noodled could not open \(path): \(reason).")
        }
        boundSocket = item
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else { return }
            MainActor.assumeIsolated { self?.serve(client) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    public func stop() {
        source?.cancel()
        source = nil
        if let boundSocket { try? removeSocket(matching: boundSocket) }
        boundSocket = nil
    }

    /// Reads the request away from the main thread, so a client that says nothing holds up nothing.
    private func serve(_ client: Int32) {
        guard let peer = Self.peer(of: client), Self.answers(peer: peer) else {
            let refusal = (try? JSONEncoder().encode(Reply(error: "noodled answers only the account it runs as, and root."))) ?? Data()
            DispatchQueue.global().async {
                let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
                try? Self.write(refusal, to: handle)
            }
            return
        }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // Held while it answers, a few seconds at most; the server holds it as long as it runs.
        DispatchQueue.global().async { [self] in
            let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
            let (data, request) = Self.receive(from: client)
            guard !data.isEmpty else { return }
            Task { @MainActor in
                let reply = if let request { await answer(request) } else { Reply(error: "noodled did not understand the request.") }
                DispatchQueue.global().async { try? Self.write(JSONEncoder().encode(reply), to: handle) }
            }
        }
    }

    /// The request a client sends, read until it is whole. Not until the client says it has no more: macOS now and
    /// then never wakes the reader for that, so a request already here waited out the limit and went unanswered.
    private nonisolated static func receive(from client: Int32) -> (data: Data, request: Request?) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = recv(client, &buffer, buffer.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return (data, try? JSONDecoder().decode(Request.self, from: data)) }
            data.append(contentsOf: buffer[..<count])
            // Only a whole object decodes, and it ends with a brace.
            if buffer[count - 1] == UInt8(ascii: "}"), let request = try? JSONDecoder().decode(Request.self, from: data) {
                return (data, request)
            }
        }
    }

    private nonisolated static func ask(_ request: Request, socket: URL) throws -> Reply {
        let descriptor: Int32
        do { descriptor = try connect(socket.path) } catch {
            throw ServerControlError("noodled is not running, or not answering at \(socket.path).", notRunning: true)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // Nothing goes to a socket another account answers, which could have put it there to listen. Root, asking a
        // system service, trusts the account the socket belongs to.
        guard let server = peer(of: descriptor), trusts(server: server, at: socket) else {
            throw ServerControlError("Another account answers at \(socket.path); noodlectl talks only to noodled running as this account or root.")
        }
        try write(JSONEncoder().encode(request), to: handle)
        shutdown(descriptor, Int32(SHUT_WR))
        guard let data = try handle.readToEnd(), let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw ServerControlError("noodled did not answer.")
        }
        return reply
    }

    /// A client can leave while the server prepares its reply, and a server can stop before a request is sent.
    private nonisolated static func write(_ data: Data, to handle: FileHandle) throws {
        try data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = send(handle.fileDescriptor, start.advanced(by: offset), buffer.count - offset, Int32(MSG_NOSIGNAL))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                offset += count
            }
        }
    }

    private nonisolated static func socket() throws -> Int32 {
        #if os(Linux)
        let descriptor = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        guard descriptor >= 0 else { throw ServerControlError("noodled could not make a socket: \(String(cString: strerror(errno))).") }
        return descriptor
    }

    private nonisolated static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ServerControlError("\(path) is too long for a socket; set socket: in the file to a shorter path.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        #if canImport(Darwin)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        return address
    }

    private nonisolated static func connect(_ path: String) throws -> Int32 {
        var address = try address(path)
        let descriptor = try socket()
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                #if os(Linux)
                Glibc.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                #else
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                #endif
            }
        }
        guard connected == 0 else {
            let reason = POSIXErrorCode(rawValue: errno) ?? .EIO
            close(descriptor)
            throw POSIXError(reason)
        }
        return descriptor
    }
    #else
    /// One pipe per data folder, named after its socket's path, which a pipe name may not contain as is.
    nonisolated static func pipeName(_ path: String) -> String {
        #"\\.\pipe\noodled-"# + String(path.lowercased().map { "\\/:".contains($0) ? "-" : $0 })
    }

    public func start() throws {
        let name = Self.pipeName(path)
        // A pipe that answers belongs to a server still running.
        if let running = try? Self.connect(name) {
            CloseHandle(running)
            throw ServerControlError("noodled is already running with its data in \(URL(fileURLWithPath: path).deletingLastPathComponent().path).")
        }
        let first = try Self.instance(name, first: true)
        let thread = Thread { [weak self] in
            var next: HANDLE? = first
            while let pipe = next {
                let connected = ConnectNamedPipe(pipe, nil) || GetLastError() == DWORD(ERROR_PIPE_CONNECTED)
                if self?.stopped ?? true { CloseHandle(pipe); return }
                next = try? Self.instance(name, first: false)
                if connected { self?.serve(pipe) } else { CloseHandle(pipe) }
            }
        }
        thread.start()
        listening = thread
    }

    public func stop() {
        stopped = true
        // Wakes the listener waiting for a client, so it sees it should stop.
        if let wake = try? Self.connect(Self.pipeName(path)) { CloseHandle(wake) }
        listening = nil
    }

    private nonisolated func serve(_ pipe: HANDLE) {
        // Held while it answers, a few seconds at most; the server holds it as long as it runs.
        DispatchQueue.global().async { [self] in
            let request = Self.readMessage(pipe).flatMap { try? JSONDecoder().decode(Request.self, from: $0) }
            Task { @MainActor in
                let reply = if let request { await answer(request) } else { Reply(error: "noodled did not understand the request.") }
                DispatchQueue.global().async {
                    if let data = try? JSONEncoder().encode(reply) { Self.writeMessage(pipe, data) }
                    FlushFileBuffers(pipe)
                    DisconnectNamedPipe(pipe)
                    CloseHandle(pipe)
                }
            }
        }
    }

    private nonisolated static func ask(_ request: Request, socket: URL) throws -> Reply {
        let pipe: HANDLE
        do { pipe = try connect(pipeName(socket.path)) } catch {
            throw ServerControlError("noodled is not running, or not answering at \(socket.path).", notRunning: true)
        }
        defer { CloseHandle(pipe) }
        guard writeMessage(pipe, try JSONEncoder().encode(request)),
              let data = readMessage(pipe), let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw ServerControlError("noodled did not answer.")
        }
        return reply
    }

    /// A pipe instance only this account may open, and only on this computer.
    private nonisolated static func instance(_ name: String, first: Bool) throws -> HANDLE {
        var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                             lpSecurityDescriptor: noodle_private_security(), bInheritHandle: false)
        let access = DWORD(PIPE_ACCESS_DUPLEX) | (first ? DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE) : 0)
        let mode = DWORD(PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS)
        let pipe = name.withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW($0, access, mode, DWORD(PIPE_UNLIMITED_INSTANCES), 65536, 65536, 0, &attributes)
        }
        guard let pipe, pipe != INVALID_HANDLE_VALUE else {
            throw ServerControlError("noodled could not open its control pipe: error \(GetLastError()).")
        }
        return pipe
    }

    private nonisolated static func connect(_ name: String) throws -> HANDLE {
        for _ in 0..<2 {
            let pipe = name.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, GENERIC_READ | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
            }
            if let pipe, pipe != INVALID_HANDLE_VALUE {
                var mode = DWORD(PIPE_READMODE_MESSAGE)
                SetNamedPipeHandleState(pipe, &mode, nil, nil)
                return pipe
            }
            guard GetLastError() == DWORD(ERROR_PIPE_BUSY) else { break }
            _ = name.withCString(encodedAs: UTF16.self) { WaitNamedPipeW($0, 2000) }
        }
        throw ServerControlError("error \(GetLastError())")
    }

    @discardableResult private nonisolated static func writeMessage(_ pipe: HANDLE, _ data: Data) -> Bool {
        var written: DWORD = 0
        return data.withUnsafeBytes { WriteFile(pipe, $0.baseAddress, DWORD($0.count), &written, nil) } && written == data.count
    }

    private nonisolated static func readMessage(_ pipe: HANDLE) -> Data? {
        var message = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var read: DWORD = 0
            let done = ReadFile(pipe, &buffer, DWORD(buffer.count), &read, nil)
            message.append(buffer, count: Int(read))
            if done { return message }
            guard GetLastError() == DWORD(ERROR_MORE_DATA), message.count < 1 << 20 else { return nil }
        }
    }
    #endif

    /// An invitation for `user` from the server answering at `socket`.
    public nonisolated static func invite(_ user: String, socket: URL) throws -> String {
        if let link = try admin(.invite(user), socket: socket).link { return link }
        throw ServerControlError("noodled did not answer.")
    }

    /// What the server answering at `socket` did with an admin action.
    public nonisolated static func admin(_ command: HubAdminCommand, socket: URL) throws -> HubAdminAnswer {
        let reply = try ask(Request(admin: command), socket: socket)
        if let answer = reply.answer { return answer }
        throw ServerControlError(reply.error ?? "noodled did not answer.")
    }

    /// Every computer the server answering at `socket` lends, with whose each is.
    public nonisolated static func computers(socket: URL) throws -> [Computer] {
        let reply = try ask(Request(computers: ComputersRequest(action: .list)), socket: socket)
        if let computers = reply.computers { return computers }
        throw ServerControlError(reply.error ?? "noodled did not answer.")
    }

    /// Tells the server answering at `socket` that someone signed in to `login`, written as in the file.
    public nonisolated static func signedIn(_ login: String, socket: URL) throws {
        _ = try said(ask(Request(signedIn: login), socket: socket))
    }

    /// Whose bots would stop if the running server started again with `file`, each as "Ada: Alfred, Jeeves".
    public nonisolated static func stopping(with file: URL, socket: URL) throws -> [String] {
        try said(ask(Request(stopping: String(contentsOf: file, encoding: .utf8)), socket: socket)).split(separator: "\n").map(String.init)
    }

    /// Every login the server's file names, with what the running server knows of its usage.
    public nonisolated static func harnesses(socket: URL) throws -> [ServerLoginStatus] {
        let reply = try ask(Request(harnesses: true), socket: socket)
        if let logins = reply.logins { return logins }
        throw ServerControlError(reply.error ?? "noodled did not answer.")
    }

    /// Hands `computer` to `user`; what the server says it did.
    public nonisolated static func lend(_ computer: String, to user: String, socket: URL) throws -> String {
        try said(ask(Request(computers: ComputersRequest(action: .lend, computer: computer, to: user)), socket: socket))
    }

    /// Takes `computer` back from whoever has it; what the server says it did.
    public nonisolated static func takeBack(_ computer: String, socket: URL) throws -> String {
        try said(ask(Request(computers: ComputersRequest(action: .return, computer: computer)), socket: socket))
    }

    private nonisolated static func said(_ reply: Reply) throws -> String {
        if let message = reply.message { return message }
        throw ServerControlError(reply.error ?? "noodled did not answer.")
    }
}

public struct ServerControlError: LocalizedError, Equatable {
    public let message: String
    /// noodled did not answer at all, which a panel shows as offline.
    public var notRunning = false
    public init(_ message: String, notRunning: Bool = false) { self.message = message; self.notRunning = notRunning }
    public var errorDescription: String? { message }
}
