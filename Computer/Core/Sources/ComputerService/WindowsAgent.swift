// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import ComputerBridge
import ComputerCore
import Foundation

/// The Noodle agent in Windows, over the virtio-serial port "org.noodle.agent" (see Computer/Resources/Windows/guest).
/// Replies and output arrive on the channel a request opened; a new hello means the agent restarted. Noodle Computer
/// reaches it through a virtio console on the Mac, ncomputerd through QEMU's socket for the same port on Linux.
/// The same frames reach Computer/Resources/Agent/NoodleAgent.swift over TCP on macOS and virtio-serial on Ubuntu.
/// TODO: Name it for what it is, a guest's agent, once the Mac's macOS kind uses it too (it has no agent yet, so its bots
/// have no terminal): the rename reaches Noodle Computer's own code, which only a Mac builds.
public final class WindowsAgent: @unchecked Sendable {
    public struct Hello: Decodable, Sendable {
        public let agent: String
        public let computer: String
        public let user: String
        public let home: String
        /// Why the agent last lost its connection, if it did.
        public let reason: String?
        public let canPaste: Bool?
    }
    private let lock = NSLock()
    /// One frame at a time: a large frame goes out in pieces, which another thread's frame must not split.
    private let writing = NSLock()
    /// Set once the other end closed, as QEMU's does when the machine stops: nothing reaches this agent again.
    private var closed = false
    private let host: FileHandle
    private let system: String
    public static let uploadChunkSize = 256 * 1024
    /// Windows' serial driver fails reads when data arrives faster than it hands it on.
    let uploadFrames: (size: Int, pause: Duration?)
    /// The guest's end, for a virtual machine to attach the port to; nil when the host end came from elsewhere.
    public let guest: FileHandle?
    private var decoder = WindowsAgentFrame.Decoder()
    private var nextChannel: UInt32 = 1
    private var handlers: [UInt32: (WindowsAgentFrame) -> Void] = [:]
    private var greeting: Hello?
    private var waiters: [CheckedContinuation<Hello, Error>] = []
    public var onHello: ((Hello) -> Void)?
    /// Runs once the other end closed, as QEMU's does when the machine stops.
    public var onClose: (@Sendable () -> Void)?
    /// What the agent does, for the host's log.
    public var log: @Sendable (String) -> Void = { _ in }

    /// Both ends of a new port: this host's, and the guest's to attach to the machine.
    public convenience init() {
        var pair: [Int32] = [0, 0]
        #if canImport(Darwin)
        socketpair(AF_UNIX, SOCK_STREAM, 0, &pair)
        #else
        socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &pair)
        #endif
        self.init(host: FileHandle(fileDescriptor: pair[0], closeOnDealloc: true),
                  guest: FileHandle(fileDescriptor: pair[1], closeOnDealloc: true), kind: .windows)
    }

    /// The host's end of a port already connected to the guest, as QEMU's socket for it.
    public convenience init(host: FileHandle, kind: ComputerKind = .windows) { self.init(host: host, guest: nil, kind: kind) }

    private init(host: FileHandle, guest: FileHandle?, kind: ComputerKind) {
        uploadFrames = kind == .windows ? (2048, .microseconds(500)) : (Self.uploadChunkSize, nil)
        system = kind.title
        self.host = host
        self.guest = guest
        #if canImport(Darwin)
        var enabled: Int32 = 1
        setsockopt(host.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        #endif
        host.readabilityHandler = { [weak self] handle in
            let data = Self.arrived(on: handle.fileDescriptor)
            if data.isEmpty {
                // The other end closed, as QEMU does when the machine stops.
                handle.readabilityHandler = nil
                guard let self else { return }
                self.lock.withLock { self.closed = true }
                self.disconnected(self.stopped)
                self.onClose?()
            } else {
                self?.receive(data)
            }
        }
    }
    deinit { host.readabilityHandler = nil }

    private var stopped: String { "\(system) stopped." }

    /// What has come in on a socket, empty once its other end has gone. `availableData` ends the program instead on
    /// Linux, when the machine stopped before reading all it was sent.
    private static func arrived(on fd: Int32) -> Data {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var count: Int
        repeat { count = recv(fd, &buffer, buffer.count, 0) } while count < 0 && errno == EINTR
        return count > 0 ? Data(buffer[..<count]) : Data()
    }

    public var hello: Hello? { lock.withLock { greeting } }

    /// Only the installed agent can say whether this session can paste into its focused application.
    public var canPaste: Bool { hello?.canPaste == true }

    public func paste(_ text: String) async throws {
        if let why = SurfacePaste.rejection(for: text) { throw ComputerError(why) }
        try Task.checkCancellation()
        guard canPaste else { throw ComputerError("This computer does not support Paste.") }
        // A guest failure can include its input. Never pass it to the log or the viewer.
        guard let data = try? await call(25, Data(text.utf8)),
              (try? JSONDecoder().decode(Bool.self, from: data)) == true else {
            throw ComputerError("The computer could not paste the text.")
        }
    }

    private func receive(_ data: Data) {
        let frames: [WindowsAgentFrame]
        do { frames = try lock.withLock { try decoder.append(data) } } catch {
            lock.withLock { decoder = WindowsAgentFrame.Decoder() }
            disconnected(error.localizedDescription)
            return
        }
        for frame in frames {
            if frame.type == 100 {
                guard let hello = try? JSONDecoder().decode(Hello.self, from: frame.payload) else { continue }
                // A new hello is a new agent: whatever the old one was doing is gone.
                log("agent \(hello.agent) hello from \(hello.computer) as \(hello.user)\(hello.reason.map { "; it had stopped: " + $0 } ?? "")")
                disconnected("\(system) restarted.")
                let waiting = lock.withLock { () -> [CheckedContinuation<Hello, Error>] in
                    greeting = hello
                    defer { waiters = [] }
                    return waiters
                }
                for waiter in waiting { waiter.resume(returning: hello) }
                onHello?(hello)
            } else if let handler = lock.withLock({ handlers[frame.channel] }) {
                handler(frame)
            }
        }
    }

    /// Fails everything waiting on the agent, as when Windows stops or restarts.
    public func disconnected(_ reason: String) {
        log("agent disconnected: \(reason)")
        let pending = lock.withLock { () -> [(UInt32, (WindowsAgentFrame) -> Void)] in
            greeting = nil
            defer { handlers = [:] }
            return Array(handlers)
        }
        for (channel, handler) in pending { handler(WindowsAgentFrame(type: 111, channel: channel, payload: Data(reason.utf8))) }
    }

    public func waitForHello() async throws -> Hello {
        try await withCheckedThrowingContinuation { continuation in
            let ready = lock.withLock { () -> Hello? in
                if let greeting { return greeting }
                waiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    /// Sends a frame, or fails whatever waits on its channel when the machine has stopped.
    public func send(_ type: UInt8, channel: UInt32, payload: Data = Data()) {
        let frame = WindowsAgentFrame(type: type, channel: channel, payload: payload).encoded
        let sent = writing.withLock { () -> Bool in
            guard !lock.withLock({ closed }) else { return false }
            do { try ComputerConnection.write(frame, to: host.fileDescriptor) } catch {
                lock.withLock { closed = true }
                return false
            }
            return true
        }
        if !sent, let handler = lock.withLock({ handlers[channel] }) {
            handler(WindowsAgentFrame(type: 111, channel: channel, payload: Data(stopped.utf8)))
        }
    }

    /// Asks the agent to say hello again, as a host does that connected after it did. Until the agent runs, as while
    /// Windows installs, nothing reads the port: on Linux an ask goes only once the one before it was read, as asks
    /// piling up would fill QEMU's socket until writing to it blocked ncomputerd. The Mac's port is not asked in a loop.
    public func ping() {
        #if os(Linux)
        var unread: Int32 = 0
        if ioctl(host.fileDescriptor, UInt(TIOCOUTQ), &unread) == 0, unread > 0 { return }
        #endif
        send(21, channel: 0)
    }

    public func restart() async throws {
        _ = try await call(24)
        // The console transport can stay open throughout a guest reboot. Invalidate the
        // old session after the acknowledgement, then wait for the next agent's hello.
        disconnected("\(system) is restarting.")
    }

    /// Opens a channel whose frames go to `handler`, on a background queue.
    public func open(_ handler: @escaping (WindowsAgentFrame) -> Void) -> UInt32 {
        lock.withLock {
            let channel = nextChannel
            nextChannel = nextChannel == UInt32.max ? 1 : nextChannel + 1
            handlers[channel] = handler
            return channel
        }
    }

    /// A fresh hello or disconnect invalidates every channel from the previous agent.
    public func isOpen(_ channel: UInt32) -> Bool { lock.withLock { handlers[channel] != nil } }

    public func close(_ channel: UInt32) { _ = lock.withLock { handlers.removeValue(forKey: channel) } }

    /// One request and its JSON result.
    @discardableResult
    public func call(_ type: UInt8, _ payload: Data = Data()) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate()
            var channel: UInt32 = 0
            channel = open { [weak self] frame in
                guard frame.type == 110 || frame.type == 111, gate.claim() else { return }
                self?.close(channel)
                if frame.type == 110 { continuation.resume(returning: frame.payload) }
                else { continuation.resume(throwing: ComputerError(String(decoding: frame.payload, as: UTF8.self))) }
            }
            send(type, channel: channel, payload: payload)
        }
    }

    @discardableResult
    public func call<T: Encodable>(_ type: UInt8, json: T) async throws -> Data {
        try await call(type, JSONEncoder().encode(json))
    }

    /// Runs a command line with cmd.exe and returns what it printed and its exit code.
    public func run(_ command: String, limit: Int = 1 << 20) async throws -> (output: String, status: Int32) {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate()
            let output = LockedData(limit: limit)
            var channel: UInt32 = 0
            channel = open { [weak self] frame in
                switch frame.type {
                case 101, 103: output.append(frame.payload)
                case 102 where gate.claim():
                    self?.close(channel)
                    let status = frame.payload.count >= 4 ? frame.payload.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) } : -1
                    continuation.resume(returning: (String(decoding: output.data, as: UTF8.self), status))
                case 111 where gate.claim():
                    self?.close(channel)
                    continuation.resume(throwing: ComputerError(String(decoding: frame.payload, as: UTF8.self)))
                default: break
                }
            }
            send(1, channel: channel, payload: (try? JSONEncoder().encode(["cmd": command])) ?? Data())
        }
    }

    // MARK: Files

    /// What the agent says of a file or folder at a Windows path, as `C:\Users\agent`.
    public func item(at path: String) async throws -> WindowsAgentItem {
        try JSONDecoder().decode(WindowsAgentItem.self, from: try await call(18, Data(path.utf8)))
    }

    /// Makes a folder, removes an item (a folder only when it is empty, as on the other computers), renames or moves one, never
    /// over another, or copies a file at the version it was listed at. Paths are the agent's own.
    public func change(_ operation: String, path: String, destination: String? = nil, version: String? = nil) async throws {
        switch operation {
        case "mkdir": _ = try await call(17, Data(path.utf8))
        case "remove":
            // Asked to, the agents take a folder with what is in it, and those already in people's computers go on doing so.
            if try await item(at: path).kind == "directory", !(try await list(path)).isEmpty {
                throw ComputerError("The folder isn’t empty. Delete what is in it first.")
            }
            _ = try await call(16, Data(path.utf8))
        case "rename":
            guard let destination else { throw ComputerError("Missing destination.") }
            _ = try await call(19, json: ["path": path, "destination": destination])
        case "copy":
            guard let destination, let version else { throw ComputerError("Missing file version or destination.") }
            _ = try await call(22, json: ["path": path, "version": version, "destination": destination])
        default: throw ComputerError("Unsupported file operation.")
        }
    }

    /// The items in a folder; with no path, the drives.
    public func list(_ path: String?) async throws -> [WindowsAgentItem] {
        try JSONDecoder().decode([WindowsAgentItem].self, from: try await call(10, Data((path ?? "").utf8)))
    }

    /// A file's bytes, as the agent sends them, to `output`; `version` is the one it was listed at, so a file that
    /// changed since fails rather than mixing two versions.
    public func read(_ path: String, version: String, into output: @escaping (Data) throws -> Void) async throws {
        let request = try JSONEncoder().encode(["path": path, "version": version])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = OnceGate()
            var channel: UInt32 = 0
            channel = open { [weak self] frame in
                switch frame.type {
                case 112:
                    do { try output(frame.payload) } catch {
                        if gate.claim() { self?.close(channel); continuation.resume(throwing: error) }
                    }
                case 113 where gate.claim(): self?.close(channel); continuation.resume()
                case 111 where gate.claim():
                    self?.close(channel)
                    continuation.resume(throwing: ComputerError(String(decoding: frame.payload, as: UTF8.self)))
                default: break
                }
            }
            send(11, channel: channel, payload: request)
        }
    }

    /// Writes a new file at `path` from `chunks`, saying how much went after each; returns the bytes sent. The agent
    /// keeps it only once all of it arrived, and when `expected` is given, only if that much did; a failure or
    /// cancellation abandons it.
    public func write<S: AsyncSequence>(_ path: String, from chunks: S, expected: Int64? = nil,
                                        progress: (Int64) async -> Void = { _ in }) async throws -> Int64 where S.Element == Data {
        let result = ResultBox()
        let channel = open { frame in result.set(frame) }
        defer { close(channel) }
        send(12, channel: channel, payload: Data(path.utf8))
        var sent: Int64 = 0
        do {
            for try await data in chunks {
                var offset = data.startIndex
                while offset < data.endIndex {
                    try Task.checkCancellation()
                    if let failure = result.failure { throw failure }
                    let end = min(offset + uploadFrames.size, data.endIndex)
                    send(14, channel: channel, payload: data.subdata(in: offset..<end))
                    offset = end
                    if let pause = uploadFrames.pause { try await Task.sleep(for: pause) }
                }
                sent += Int64(data.count)
                await progress(sent)
            }
            try Task.checkCancellation()
            if let expected, sent != expected { throw ComputerError("The selected file changed during import.") }
            send(15, channel: channel)
            try await result.wait()
            return sent
        } catch {
            send(23, channel: channel)
            throw error
        }
    }
}

/// A file or folder as the agent describes it.
public struct WindowsAgentItem: Decodable, Equatable, Sendable {
    public let name: String
    public let kind: String
    public let size: Int64
    public let modified: Int64
    public let version: String
    public let hidden: Bool?

    public init(name: String, kind: String, size: Int64, modified: Int64, version: String, hidden: Bool?) {
        self.name = name; self.kind = kind; self.size = size; self.modified = modified; self.version = version; self.hidden = hidden
    }
}

/// A client's PowerShell console in Windows, through the agent's ConPTY session, with its output kept for reading back.
@MainActor public final class WindowsAgentShell: ReplayedShell {
    public let id = UUID()
    private let agent: WindowsAgent
    private let current: () -> WindowsAgent?
    private let channel: UInt32
    public var replay = TerminalReplay()
    private var ended = false
    /// It ends with the agent it was opened through, as when Windows starts again.
    public var exited: Bool { ended || current() !== agent }

    /// `current` is the agent the computer has now; `command` is the shell it runs, PowerShell in Windows and the
    /// account's login zsh in macOS.
    public init(agent: WindowsAgent, current: @escaping () -> WindowsAgent?, command: String = "powershell.exe -NoLogo") {
        self.agent = agent
        self.current = current
        var number: UInt32 = 0
        weak var weakSelf: WindowsAgentShell?
        number = agent.open { frame in
            Task { @MainActor in
                switch frame.type {
                case 101: weakSelf?.replay.append(frame.payload)
                case 102, 111: weakSelf?.ended = true
                default: break
                }
            }
        }
        channel = number
        weakSelf = self
        let request: [String: Any] = ["cmd": command, "pty": true, "cols": 120, "rows": 30]
        agent.send(1, channel: channel, payload: (try? JSONSerialization.data(withJSONObject: request)) ?? Data())
    }

    public func write(_ data: Data) async throws { agent.send(2, channel: channel, payload: data) }

    public func resize(columns: Int, rows: Int) async throws {
        var size = Data()
        withUnsafeBytes(of: Int16(clamping: columns).littleEndian) { size.append(contentsOf: $0) }
        withUnsafeBytes(of: Int16(clamping: rows).littleEndian) { size.append(contentsOf: $0) }
        agent.send(3, channel: channel, payload: size)
    }

    public func close() async {
        ended = true
        agent.send(5, channel: channel)
        agent.close(channel)
    }
}

private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func append(_ data: Data) { lock.withLock { if buffer.count < limit { buffer.append(data.prefix(limit - buffer.count)) } } }
    var data: Data { lock.withLock { buffer } }
}

/// The outcome of an upload: the agent's result, or the error that ended it early.
private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<Void, Error>?
    private var waiter: CheckedContinuation<Void, Error>?
    var failure: Error? { lock.withLock { if case .failure(let error) = outcome { return error }; return nil } }
    func set(_ frame: WindowsAgentFrame) {
        let result: Result<Void, Error>
        switch frame.type {
        case 110: result = .success(())
        case 111: result = .failure(ComputerError(String(decoding: frame.payload, as: UTF8.self)))
        default: return
        }
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            guard outcome == nil else { return nil }
            outcome = result
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: result)
    }
    func wait() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let ready = lock.withLock { () -> Result<Void, Error>? in
                if let outcome { return outcome }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}
