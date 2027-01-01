// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The guest's end of the agent's port in tests: says hello and answers frames as `answer` decides, as NoodleAgent.cs
/// does in Windows and NoodleAgent.swift in macOS. Never shipped.
public final class StandInGuest: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var closed = false
    private var decoder = WindowsAgentFrame.Decoder()

    public init(_ handle: FileHandle, answer: @escaping (WindowsAgentFrame, StandInGuest) -> Void) {
        self.handle = handle
        #if canImport(Darwin)
        var enabled: Int32 = 1
        if setsockopt(handle.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            fatalError("Stand-in guest could not disable SIGPIPE: \(String(cString: strerror(errno)))")
        }
        #endif
        handle.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            // availableData can also trap on Linux if the host resets a socket with unread data.
            var bytes = [UInt8](repeating: 0, count: 1 << 16)
            var count: Int
            repeat { count = recv(handle.fileDescriptor, &bytes, bytes.count, 0) } while count < 0 && errno == EINTR
            guard count > 0 else {
                if count < 0 { Self.checkDisconnect(errno, operation: "read") }
                self.lock.withLock { self.closed = true }
                handle.readabilityHandler = nil
                return
            }
            guard let frames = try? self.lock.withLock({ try self.decoder.append(Data(bytes.prefix(count))) }) else { return }
            for frame in frames {
                guard !self.lock.withLock({ self.closed }) else { return }
                answer(frame, self)
            }
        }
    }

    deinit { handle.readabilityHandler = nil }

    private static func checkDisconnect(_ code: Int32, operation: String) {
        guard code == EPIPE || code == ECONNRESET || code == ENOTCONN else {
            fatalError("Stand-in guest \(operation) failed (\(code)): \(String(cString: strerror(code)))")
        }
    }

    /// Its hello, from the home Windows' agent has, or another's, as macOS's `/Users/agent`.
    public func hello(home: String = "C:\\Users\\agent") {
        let said: [String: String] = ["agent": "test", "computer": "NOODLE", "user": "agent", "home": home]
        send(100, channel: 0, payload: (try? JSONSerialization.data(withJSONObject: said)) ?? Data())
    }

    public func send(_ type: UInt8, channel: UInt32, payload: Data = Data()) {
        // The test can tear down the host while the guest is still answering its last request.
        lock.withLock {
            guard !closed else { return }
            let frame = WindowsAgentFrame(type: type, channel: channel, payload: payload)
            frame.encoded.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let start = bytes.baseAddress!.advanced(by: offset)
                    #if canImport(Darwin)
                    let count = Darwin.send(handle.fileDescriptor, start, bytes.count - offset, 0)
                    #else
                    let count = Glibc.send(handle.fileDescriptor, start, bytes.count - offset, Int32(MSG_NOSIGNAL))
                    #endif
                    if count > 0 { offset += count; continue }
                    let code = count == 0 ? EIO : errno
                    if code == EINTR { continue }
                    Self.checkDisconnect(code, operation: "write")
                    closed = true
                    return
                }
            }
        }
    }
}
