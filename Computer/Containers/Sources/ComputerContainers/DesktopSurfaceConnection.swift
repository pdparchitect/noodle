// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import Foundation
import SurfaceWire

/// Client of a Desktop image's desktop-surface helper, which serves the X screen and takes input on a guest vsock
/// port. It sends only the tiles that changed; the picture here keeps the rest. Requests are serialized: one
/// connection, one request at a time. Plain bytes, so ncomputerd reads desktops as the Mac's `DesktopSurface` does.
public final class DesktopSurfaceConnection: @unchecked Sendable {
    public static let port: UInt32 = 5100
    static let clipboardLimit = 1 << 20

    /// A desktop's picture: BGRX, `width * 4` bytes a row.
    public struct Frame: Sendable {
        public var width: Int
        public var height: Int
        public var pixels: [UInt8]
        /// Whether anything changed since the last frame.
        public var changed: Bool

        public init(width: Int, height: Int, pixels: [UInt8], changed: Bool) {
            self.width = width; self.height = height; self.pixels = pixels; self.changed = changed
        }
    }

    private let dial: @Sendable () async throws -> FileHandle
    private let queue = DispatchQueue(label: "ncomputerd.desktop-surface")
    private let connecting = Connector()
    private var picture: Frame?

    public init(dial: @escaping @Sendable () async throws -> FileHandle) { self.dial = dial }

    public func frame() async throws -> Frame {
        try await perform { try self.readFrame($0) }
    }

    public func send(_ input: SurfaceInput) async throws {
        // The desktop takes whole key presses, so a held key is pressed once and its release dropped.
        if case .hold(_, pressed: false) = input { return }
        let request = Self.request(for: input)
        try await perform { try Self.write(request, to: $0) }
    }

    public func close() async { try? await connecting.reset()?.close() }

    private func perform<T: Sendable>(_ body: @escaping @Sendable (FileHandle) throws -> T) async throws -> T {
        let handle = try await connecting.handle(dial)
        guard !Task.isCancelled else { throw CancellationError() }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                queue.async { continuation.resume(with: Result { try body(handle) }) }
            }
        } catch {
            // A broken or confused stream cannot be resynchronized; start a new one next time.
            try? await connecting.reset()?.close()
            picture = nil
            throw error
        }
    }

    private func readFrame(_ handle: FileHandle) throws -> Frame {
        try Self.write(Data([1]), to: handle)
        let header = try Self.words(3, from: handle)
        let (width, height, tiles) = (Int(header[0]), Int(header[1]), Int(header[2]))
        guard (1...16_384).contains(width), (1...16_384).contains(height), tiles <= width * height else {
            throw ComputerError("The desktop sent an invalid frame.")
        }
        var frame = picture?.width == width && picture?.height == height ? picture! : Frame(width: width, height: height,
                                                                                           pixels: [UInt8](repeating: 0, count: width * height * 4), changed: true)
        frame.changed = picture == nil || tiles > 0
        for _ in 0..<tiles {
            let tile = try Self.words(4, from: handle).map(Int.init)
            let (x, y, w, h) = (tile[0], tile[1], tile[2], tile[3])
            guard w > 0, h > 0, x + w <= width, y + h <= height else { throw ComputerError("The desktop sent an invalid frame.") }
            let rows = try Self.read(w * h * 4, from: handle)
            rows.withUnsafeBytes { source in
                frame.pixels.withUnsafeMutableBytes { target in
                    for row in 0..<h {
                        memcpy(target.baseAddress! + ((y + row) * width + x) * 4, source.baseAddress! + row * w * 4, w * 4)
                    }
                }
            }
        }
        picture = frame
        return frame
    }

    /// What the helper takes for each kind of input.
    public static func request(for input: SurfaceInput) -> Data {
        func words(_ values: [Double]) -> Data {
            values.reduce(into: Data()) { data, value in
                withUnsafeBytes(of: Int32(clamping: Int(value.rounded())).littleEndian) { data.append(contentsOf: $0) }
            }
        }
        switch input {
        case .pointer(let phase, let x, let y, _):
            let code: [SurfaceInput.Phase: UInt8] = [.move: 0, .down: 1, .drag: 2, .up: 3]
            return Data([2, code[phase] ?? 0]) + words([x, y])
        // A helper in an older image takes the secondary button's phases as moves.
        case .secondary(let phase, let x, let y):
            let code: [SurfaceInput.Phase: UInt8] = [.move: 0, .down: 4, .drag: 5, .up: 6]
            return Data([2, code[phase] ?? 0]) + words([x, y])
        case .scroll(let x, let y, let dx, let dy):
            return Data([3]) + words([x, y, dx, dy])
        case .key(let key):
            let keysyms: [SurfaceInput.Key: UInt32] = [.enter: 0xff0d, .tab: 0xff09, .escape: 0xff1b, .backspace: 0xff08,
                                                       .space: 0x20, .left: 0xff51, .up: 0xff52, .right: 0xff53, .down: 0xff54]
            return Data([4]) + withUnsafeBytes(of: (keysyms[key] ?? 0).littleEndian) { Data($0) }
        case .hold(let key, _):
            return request(for: SurfaceInput.Key(rawValue: key).map(SurfaceInput.key) ?? .text(key))
        case .text(let text):
            let bytes = Data(text.utf8.prefix(65_536))
            return Data([5]) + withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { Data($0) } + bytes
        }
    }

    private static func write(_ data: Data, to handle: FileHandle) throws { try handle.write(contentsOf: data) }

    private static func read(_ count: Int, from handle: FileHandle) throws -> Data {
        var data = Data(capacity: count)
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
                throw ComputerError("The desktop connection closed.")
            }
            data.append(chunk)
        }
        return data
    }

    private static func words(_ count: Int, from handle: FileHandle) throws -> [UInt32] {
        let data = try read(count * 4, from: handle)
        return (0..<count).map { index in
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)) }
        }
    }

    /// Callers that arrive while a dial is under way share it.
    private actor Connector {
        private var dialing: Task<FileHandle, Error>?
        func handle(_ dial: @escaping @Sendable () async throws -> FileHandle) async throws -> FileHandle {
            let task = dialing ?? Task { try await dial() }
            dialing = task
            do { return try await task.value } catch {
                dialing = nil
                throw error
            }
        }
        func reset() async -> FileHandle? {
            defer { dialing = nil }
            return try? await dialing?.value
        }
    }
}
