// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@_exported import CSurfaceEncoding
import Crypto
import Foundation

/// One encoded picture as viewers take it, and as Noodle Computer's encoder gives it on the Mac: the parameter sets
/// apart, on key frames only, and the frame's NAL units each with a four-byte big-endian length before it.
public struct H264Frame: Equatable, Sendable {
    public var keyFrame: Bool
    public var parameterSets: [Data]
    public var sample: Data

    /// From NAL units with start codes, as openh264 writes them.
    public init(annexB stream: Data, keyFrame: Bool) {
        self.keyFrame = keyFrame
        parameterSets = []
        sample = Data()
        let bytes = [UInt8](stream)
        var starts: [(code: Int, unit: Int)] = []
        var index = 0
        while index + 2 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                starts.append((index > 0 && bytes[index - 1] == 0 ? index - 1 : index, index + 3))
                index += 3
            } else {
                index += 1
            }
        }
        for (position, start) in starts.enumerated() {
            let end = position + 1 < starts.count ? starts[position + 1].code : bytes.count
            guard start.unit < end else { continue }
            let unit = Data(bytes[start.unit..<end])
            switch unit[unit.startIndex] & 0x1f {
            case 7, 8: parameterSets.append(unit)
            default:
                withUnsafeBytes(of: UInt32(unit.count).bigEndian) { sample.append(contentsOf: $0) }
                sample.append(unit)
            }
        }
        if !keyFrame { parameterSets = [] }
    }
}

/// Cisco's OpenH264, which every live view is encoded with. Cisco's patent licence covers only its own build,
/// downloaded by itself to the machine that uses it, and has whoever runs it able to turn it off: so a service fetches
/// Cisco's file the first time someone watches, checks it against the checksum Cisco publishes beside it, and loads
/// it, and `openh264: false` in its file keeps it from doing either. The headers it is built with
/// (CSurfaceEncoding/openh264) are of the same release, which loading checks.
@MainActor public final class OpenH264 {
    /// What Cisco's licence has every program that uses it say.
    public static let notice = "OpenH264 Video Codec provided by Cisco Systems, Inc."
    public static let version = "2.7.0"

    public struct Download: Sendable {
        public var url: URL
        public var sha256: String
        public init(url: URL, sha256: String) { self.url = url; self.sha256 = sha256 }
    }

    /// Cisco's build for this machine, with the SHA-256 Cisco publishes for it; nil where Cisco offers none.
    public nonisolated static let cisco: Download? = {
        #if arch(arm64)
        return Download(url: URL(string: "https://ciscobinary.openh264.org/libopenh264-2.7.0-linux-arm64.8.so.bz2")!,
                        sha256: "9ac664b0154fd0868491c2a904397b8a05779874c0603b8b1f16ad15de1ffd82")
        #elseif arch(x86_64)
        return Download(url: URL(string: "https://ciscobinary.openh264.org/libopenh264-2.7.0-linux64.8.so.bz2")!,
                        sha256: "1522f873a482923c5ec018a4415e1866898197528828c50f90fd300c94620df3")
        #else
        return nil
        #endif
    }()

    /// Where it is kept once downloaded: in the service's `Runtime` folder.
    public let file: URL
    let allowed: Bool
    let download: Download?
    /// The service that uses it, such as ncomputerd, as what it says names it.
    let service: String
    private var fetching: Task<Void, Error>?

    public init(data: URL, allowed: Bool, download: Download? = OpenH264.cisco, service: String) {
        file = data.appendingPathComponent("Runtime", isDirectory: true).appendingPathComponent("libopenh264-\(Self.version).so")
        self.allowed = allowed
        self.download = download
        self.service = service
    }

    /// Ready to encode: loaded, after downloading it the first time. A second viewer meanwhile waits for the same
    /// download.
    public func ready() async throws {
        guard allowed else {
            throw SurfaceEncodingError("Live views are off on this machine: \(service).yaml has openh264: false, which keeps \(service) from downloading and using Cisco's OpenH264.")
        }
        if nc_h264_loaded() != 0 { return }
        if !FileManager.default.fileExists(atPath: file.path) {
            if let fetching {
                try await fetching.value
            } else {
                let task = Task { try await self.fetch() }
                fetching = task
                defer { fetching = nil }
                try await task.value
            }
        }
        try load(file)
        print("\(service): live views use \(Self.notice)")
    }

    /// Cisco's file, kept only when it is the one whose checksum Cisco publishes.
    public func fetch() async throws {
        guard let download else { throw SurfaceEncodingError("Cisco offers no OpenH264 for this kind of machine, so \(service) cannot show live views.") }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let packed = folder.appendingPathComponent(file.lastPathComponent + ".bz2.part")
        defer { try? FileManager.default.removeItem(at: packed) }
        print("\(service): downloading Cisco's OpenH264 \(Self.version) for live views")
        try await Self.output("curl", ["-fsSL", "-o", packed.path, download.url.absoluteString])
        let library = try await Self.output("bzip2", ["-dc", packed.path])
        guard SHA256.hash(data: library).map({ String(format: "%02x", $0) }).joined() == download.sha256 else {
            throw SurfaceEncodingError("The OpenH264 download did not match the checksum Cisco publishes, so \(service) did not use it.")
        }
        try library.write(to: file, options: .atomic)
    }

    /// Loads the library at `file`, as a test does with Cisco's file given to it.
    public func load(_ file: URL) throws {
        switch nc_h264_load(file.path) {
        case 0: return
        case -2: throw SurfaceEncodingError("\(file.path) is not Cisco's OpenH264 \(Self.version), which \(service) is built for.")
        default: throw SurfaceEncodingError("\(service) could not load Cisco's OpenH264 from \(file.path).")
        }
    }

    /// What `name`, found on the system's path, writes, once it ends well.
    @discardableResult private static func output(_ name: String, _ arguments: [String]) async throws -> Data {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [name] + arguments
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let said = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw SurfaceEncodingError("\(name) failed: \(String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            return data
        }.value
    }
}

/// openh264, kept to one thread of work at a time by its caller.
public final class H264Encoder: @unchecked Sendable {
    public let width: Int, height: Int
    private let encoder: OpaquePointer

    public init(width: Int, height: Int, fps: Int, bitRate: Int) throws {
        guard let encoder = nc_h264_open(Int32(width), Int32(height), Int32(fps), Int32(bitRate)) else {
            throw SurfaceEncodingError("Could not start encoding the picture.")
        }
        self.encoder = encoder
        self.width = width
        self.height = height
    }

    deinit { nc_h264_close(encoder) }

    public func setBitRate(_ bitRate: Int) { nc_h264_set_bit_rate(encoder, Int32(bitRate)) }

    /// The picture as a frame, or nil when openh264 skipped it. `pixels` are BGRX, at least as large as the encoder.
    public func encode(_ pixels: [UInt8], stride: Int, keyFrame: Bool, at seconds: Double) throws -> H264Frame? {
        var out: UnsafePointer<UInt8>?
        var key: Int32 = 0
        let length = pixels.withUnsafeBufferPointer { buffer in
            nc_h264_encode(encoder, buffer.baseAddress, Int32(stride), keyFrame ? 1 : 0, UInt64(max(0, seconds) * 1000), &out, &key)
        }
        guard length >= 0 else { throw SurfaceEncodingError("Could not encode the picture.") }
        guard length > 0, let out else { return nil }
        return H264Frame(annexB: Data(bytes: out, count: Int(length)), keyFrame: key != 0)
    }
}

/// Still pictures of a surface, as bots' cards show them.
public enum JPEG {
    public static func encode(_ pixels: [UInt8], width: Int, height: Int, stride: Int, quality: Int) -> Data? {
        var out: UnsafeMutablePointer<UInt8>?
        var size: UInt = 0
        let result = pixels.withUnsafeBufferPointer { nc_jpeg_encode($0.baseAddress, Int32(width), Int32(height), Int32(stride), Int32(quality), &out, &size) }
        guard result == 0, let out else { return nil }
        defer { nc_jpeg_free(out) }
        return Data(bytes: out, count: Int(size))
    }
}

/// Why a picture could not be encoded, or OpenH264 not used.
public struct SurfaceEncodingError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
