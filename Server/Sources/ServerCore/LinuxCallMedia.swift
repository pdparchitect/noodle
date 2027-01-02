// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Foundation
import Glibc
import HubCompanions
import HubLink
import NoodleCore
import NoodleHarnessExecution
import TrustedFiles

enum LinuxCallMedia {
    static var available: Bool { (try? helper()) != nil && hasOpus }
    private static var hasOpus: Bool { (try? LinkCallEncoder()) != nil && (try? LinkCallDecoder()) != nil }

    /// Why bots on these harnesses cannot call, such as after an update that left the helper out, or when others could
    /// change it; nil when they can, or none of the harnesses has a voice.
    static func notice(for harnesses: some Sequence<HarnessProvider>) -> String? {
        notice(for: harnesses, helper: Result { try helper() }, opus: hasOpus)
    }

    static func notice(for harnesses: some Sequence<HarnessProvider>, helper: Result<URL, any Error>, opus: Bool) -> String? {
        guard harnesses.contains(where: { !$0.voices.isEmpty }) else { return nil }
        let reason: String
        switch helper {
        case .success where opus: return nil
        case .success: reason = "the Opus library is missing. On Ubuntu, run sudo apt install libopus0. Elsewhere the package may be called opus. "
            + "Then restart noodled."
        case .failure(let untrusted as TrustedFileError): reason = untrusted.message
        case .failure: reason = "webrtc-helper is missing beside noodled. Unpack the download noodled came from and run sudo noodled/noodled setup there. "
            + "It keeps your configuration."
        }
        return "Bots can't call: " + reason
    }

    private static func helper() throws -> URL {
        guard let executable = Bundle.main.executableURL else { throw PeerError.unavailable }
        let url = executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("webrtc-helper")
        try TrustedFile.check(url, service: "noodled")
        guard url.resolvingSymlinksInPath() == url, FileManager.default.isExecutableFile(atPath: url.path),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw PeerError.unavailable }
        return url
    }

    static func makePeer() -> any VoiceCallPeering {
        LinuxCallPeer { try VoiceSandbox.start(helper(), input: $0, output: $1) }
    }

    static func makeAudio(_ peer: any VoiceCallPeering, send: @escaping @Sendable (Data) -> Void) throws -> @Sendable (Data) -> Void {
        let bridge = try HubCallAudio(peer: peer, send: send)
        return { bridge.receive($0) }
    }
}

private enum PeerError: Error { case unavailable, disconnected, invalidFrame }

/// One call, one isolated peer. Never print any frames, including failures.
struct PeerFrame {
    let tag: UInt8
    let body: Data

    init(_ tag: UInt8, _ body: Data) {
        self.tag = tag
        self.body = body
    }

    static func read(from pipe: FileHandle) throws -> PeerFrame {
        func exact(_ count: Int) throws -> Data {
            var bytes = Data()
            while bytes.count < count {
                guard let chunk = try pipe.read(upToCount: count - bytes.count), !chunk.isEmpty else {
                    throw PeerError.disconnected
                }
                bytes += chunk
            }
            return bytes
        }
        let size = try exact(4).reduce(0) { $0 * 256 + Int($1) }
        guard (1...65537).contains(size) else { throw PeerError.invalidFrame }
        let tag = try exact(1).first!
        switch tag {
        case UInt8(ascii: "O") where size > 1, UInt8(ascii: "R") where size == 1,
             UInt8(ascii: "P") where (2...1276).contains(size):
            return PeerFrame(tag, try exact(size - 1))
        default: throw PeerError.invalidFrame // F is terminal too. Never surface the child's text.
        }
    }

    func write(to pipe: FileHandle) throws {
        var size = UInt32(body.count + 1).bigEndian
        let frame = withUnsafeBytes(of: &size) { Data($0) } + Data([tag]) + body
        // A stuck helper must never prevent hangup. Writes are nonblocking and
        // a full pipe gets one bounded deadline, even for a long SDP.
        let deadline = DispatchTime.now() + .seconds(1)
        try frame.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                var fd = pollfd(fd: pipe.fileDescriptor, events: Int16(POLLOUT), revents: 0)
                let now = DispatchTime.now()
                guard now < deadline else { throw PeerError.disconnected }
                let ms = Int32((deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000)
                let ready = poll(&fd, 1, ms)
                if ready < 0 && errno == EINTR { continue }
                guard ready > 0, fd.revents & Int16(POLLOUT) != 0 else { throw PeerError.disconnected }
                let n = Glibc.write(fd.fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw PeerError.disconnected }
                sent += n
            }
        }
    }
}

final class LinuxCallPeer: VoiceCallPeering, @unchecked Sendable {
    private let lock = NSLock()
    private var voice: (@Sendable ([Int16]) -> Void)?
    private var failure: (@MainActor @Sendable () -> Void)?
    var onVoice: (@Sendable ([Int16]) -> Void)? {
        get { lock.withLock { voice } }
        set { lock.withLock { voice = newValue } }
    }
    var onFailure: (@MainActor @Sendable () -> Void)? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    private enum State { case idle, gathering, offered, connecting, connected, closed }
    private let queue = DispatchQueue(label: "noodled.voice")
    private let start: (Pipe, Pipe) throws -> Process
    private var state = State.idle
    private var child: Process?
    private var input: FileHandle?
    private var encoder: LinkCallEncoder?
    private var decoder: LinkCallDecoder?
    private var offer: CheckedContinuation<String, Error>?

    init(start: @escaping (Pipe, Pipe) throws -> Process) {
        self.start = start
    }

    deinit { stop() }

    func makeOffer() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard state == .idle else { return continuation.resume(throwing: PeerError.disconnected) }
                    state = .gathering
                    offer = continuation
                    do {
                        encoder = try LinkCallEncoder()
                        decoder = try LinkCallDecoder()
                        let to = Pipe(), from = Pipe()
                        input = to.fileHandleForWriting
                        _ = signal(SIGPIPE, SIG_IGN) // As for other Linux harness pipes, surface a lost reader as EPIPE.
                        guard fcntl(to.fileHandleForWriting.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
                            throw PeerError.unavailable
                        }
                        child = try start(to, from)
                        timeout(.gathering, after: 6)
                        let output = from.fileHandleForReading
                        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                            defer { try? output.close() }
                            do {
                                while true {
                                    let frame = try PeerFrame.read(from: output)
                                    guard let peer = self, peer.queue.sync(execute: { peer.receive(frame) }) else { break }
                                }
                            } catch {
                                self?.queue.async { [weak self] in self?.finish(failed: true) }
                            }
                        }
                    } catch { finish(failed: true) }
                }
            }
        } onCancel: { self.close() }
    }

    private func timeout(_ expected: State, after seconds: Int) {
        queue.asyncAfter(deadline: .now() + .seconds(seconds)) { [weak self] in
            guard let self, self.state == expected else { return }
            self.finish(failed: true)
        }
    }

    func accept(answer: String) async throws {
        try queue.sync {
            guard state == .offered, let input, (1...65536).contains(answer.utf8.count) else {
                finish(failed: false)
                throw PeerError.invalidFrame
            }
            do { try PeerFrame(UInt8(ascii: "A"), Data(answer.utf8)).write(to: input) }
            catch {
                finish(failed: false)
                throw error
            }
            state = .connecting
            timeout(.connecting, after: 30)
        }
    }

    private func receive(_ frame: PeerFrame) -> Bool {
        switch (state, frame.tag) {
        case (.gathering, UInt8(ascii: "O")):
            guard let sdp = String(data: frame.body, encoding: .utf8) else { break }
            state = .offered
            offer?.resume(returning: sdp)
            offer = nil
            timeout(.offered, after: 45)
            return true
        case (.connecting, UInt8(ascii: "R")):
            state = .connected
            return true
        case (.connected, UInt8(ascii: "P")):
            if let samples = try? decoder?.decode(frame.body) { onVoice?(samples) }
            return true
        case (.connecting, UInt8(ascii: "P")): return true
        default: break
        }
        finish(failed: true)
        return false
    }

    func hear(_ samples: [Int16]) {
        queue.sync {
            guard state == .connected, let input, let encoder else { return }
            do {
                for packet in try encoder.encode(samples) {
                    try PeerFrame(UInt8(ascii: "P"), packet).write(to: input)
                }
            } catch { finish(failed: true) }
        }
    }

    func close() {
        queue.async { [self] in finish(failed: false) }
    }

    private func finish(failed: Bool) {
        guard state != .closed else { return }
        let notify = failed && offer == nil
        state = .closed
        offer?.resume(throwing: PeerError.disconnected)
        offer = nil
        stop()
        if notify, let failure = onFailure { Task { @MainActor in failure() } }
    }

    private func stop() {
        try? input?.close()
        input = nil
        guard let child else { return }
        self.child = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(1)) {
            if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
        }
    }
}
#endif
