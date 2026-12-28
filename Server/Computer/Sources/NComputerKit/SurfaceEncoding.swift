// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CSurfaceEncoding
import ComputerBridge
import ComputerContainers
import Crypto
import Foundation

/// One encoded picture as viewers take it, and as Noodle Computer's encoder gives it on the Mac: the parameter sets
/// apart, on key frames only, and the frame's NAL units each with a four-byte big-endian length before it.
struct H264Frame: Equatable {
    var keyFrame: Bool
    var parameterSets: [Data]
    var sample: Data

    /// From NAL units with start codes, as openh264 writes them.
    init(annexB stream: Data, keyFrame: Bool) {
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
/// downloaded by itself to the machine that uses it, and has whoever runs it able to turn it off: so ncomputerd fetches
/// Cisco's file the first time someone watches, checks it against the checksum Cisco publishes beside it, and loads
/// it, and `openh264: false` in ncomputerd.yaml keeps it from doing either. The headers it is built with
/// (CSurfaceEncoding/openh264) are of the same release, which loading checks.
@MainActor public final class OpenH264 {
    /// What Cisco's licence has every program that uses it say.
    public static let notice = "OpenH264 Video Codec provided by Cisco Systems, Inc."
    static let version = "2.7.0"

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

    /// Where it is kept once downloaded: in ncomputerd's `Runtime` folder.
    let file: URL
    let allowed: Bool
    let download: Download?
    private var fetching: Task<Void, Error>?

    public init(data: URL, allowed: Bool, download: Download? = OpenH264.cisco) {
        file = data.appendingPathComponent("Runtime", isDirectory: true).appendingPathComponent("libopenh264-\(Self.version).so")
        self.allowed = allowed
        self.download = download
    }

    /// Ready to encode: loaded, after downloading it the first time. A second viewer meanwhile waits for the same
    /// download.
    func ready() async throws {
        guard allowed else {
            throw ComputerBridgeError("Live views are off on this machine: ncomputerd.yaml has openh264: false, which keeps ncomputerd from downloading and using Cisco's OpenH264.")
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
        try Self.load(file)
        print("ncomputerd: live views use \(Self.notice)")
    }

    /// Cisco's file, kept only when it is the one whose checksum Cisco publishes.
    func fetch() async throws {
        guard let download else { throw ComputerBridgeError("Cisco offers no OpenH264 for this kind of machine, so ncomputerd cannot show live views.") }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let packed = folder.appendingPathComponent(file.lastPathComponent + ".bz2.part")
        defer { try? FileManager.default.removeItem(at: packed) }
        print("ncomputerd: downloading Cisco's OpenH264 \(Self.version) for live views")
        try await QEMUWindows.run("curl", ["-fsSL", "-o", packed.path, download.url.absoluteString])
        let library = try await QEMUWindows.output("bzip2", ["-dc", packed.path])
        guard SHA256.hash(data: library).map({ String(format: "%02x", $0) }).joined() == download.sha256 else {
            throw ComputerBridgeError("The OpenH264 download did not match the checksum Cisco publishes, so ncomputerd did not use it.")
        }
        try library.write(to: file, options: .atomic)
    }

    static func load(_ file: URL) throws {
        switch nc_h264_load(file.path) {
        case 0: return
        case -2: throw ComputerBridgeError("\(file.path) is not Cisco's OpenH264 \(version), which ncomputerd is built for.")
        default: throw ComputerBridgeError("ncomputerd could not load Cisco's OpenH264 from \(file.path).")
        }
    }
}

/// openh264, kept to one thread of work at a time by its caller.
final class H264Encoder: @unchecked Sendable {
    let width: Int, height: Int
    private let encoder: OpaquePointer

    init(width: Int, height: Int, fps: Int, bitRate: Int) throws {
        guard let encoder = nc_h264_open(Int32(width), Int32(height), Int32(fps), Int32(bitRate)) else {
            throw ComputerBridgeError("ncomputerd could not start encoding this computer's screen.")
        }
        self.encoder = encoder
        self.width = width
        self.height = height
    }

    deinit { nc_h264_close(encoder) }

    func setBitRate(_ bitRate: Int) { nc_h264_set_bit_rate(encoder, Int32(bitRate)) }

    /// The picture as a frame, or nil when openh264 skipped it. `pixels` are BGRX, at least as large as the encoder.
    func encode(_ pixels: [UInt8], stride: Int, keyFrame: Bool, at seconds: Double) throws -> H264Frame? {
        var out: UnsafePointer<UInt8>?
        var key: Int32 = 0
        let length = pixels.withUnsafeBufferPointer { buffer in
            nc_h264_encode(encoder, buffer.baseAddress, Int32(stride), keyFrame ? 1 : 0, UInt64(max(0, seconds) * 1000), &out, &key)
        }
        guard length >= 0 else { throw ComputerBridgeError("ncomputerd could not encode this computer's screen.") }
        guard length > 0, let out else { return nil }
        return H264Frame(annexB: Data(bytes: out, count: Int(length)), keyFrame: key != 0)
    }
}

/// Still pictures of a computer's screen, as bots' cards show them.
enum JPEG {
    static func encode(_ pixels: [UInt8], width: Int, height: Int, stride: Int, quality: Int) -> Data? {
        var out: UnsafeMutablePointer<UInt8>?
        var size: UInt = 0
        let result = pixels.withUnsafeBufferPointer { nc_jpeg_encode($0.baseAddress, Int32(width), Int32(height), Int32(stride), Int32(quality), &out, &size) }
        guard result == 0, let out else { return nil }
        defer { nc_jpeg_free(out) }
        return Data(bytes: out, count: Int(size))
    }
}

/// A card of a computer's screen, a Desktop's, Windows' or macOS's, as Noodle Computer's `ComputerPreviewSnapshot`
/// makes it on the Mac: a picture only once the screen shows something, waiting up to eight seconds for one, as just
/// after the computer started.
enum PreviewPicture {
    static func capture(_ frame: () async throws -> DesktopSurfaceConnection.Frame?) async -> Data? {
        let deadline = ContinuousClock.now + .seconds(8)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if let frame = try? await frame(), isUseful(frame.pixels, width: frame.width, height: frame.height),
               let picture = card(frame.pixels, width: frame.width, height: frame.height) {
                return picture
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// What a card carries at most, as on the Mac, where the wire takes no more.
    static let limit = 512_000

    /// The screen as a card: the largest of 1440, 1080 and 720 pixels across its longer side, no larger than it is,
    /// that fits the limit, at the best quality that does, as the Mac makes it.
    static func card(_ pixels: [UInt8], width: Int, height: Int) -> Data? {
        for side in [1440, 1080, 720] {
            let scale = min(1, Double(side) / Double(max(width, height)))
            let (toWidth, toHeight) = (max(1, Int(Double(width) * scale)), max(1, Int(Double(height) * scale)))
            var smaller = pixels
            if (toWidth, toHeight) != (width, height) {
                smaller = [UInt8](repeating: 0, count: toWidth * toHeight * 4)
                pixels.withUnsafeBufferPointer { from in
                    smaller.withUnsafeMutableBufferPointer { to in
                        nc_bgrx_shrink(from.baseAddress, Int32(width), Int32(height), Int32(width * 4), to.baseAddress, Int32(toWidth), Int32(toHeight))
                    }
                }
            }
            for quality in [92, 85] {
                if let picture = JPEG.encode(smaller, width: toWidth, height: toHeight, stride: toWidth * 4, quality: quality),
                   picture.count <= limit { return picture }
            }
        }
        return nil
    }

    /// Whether enough of the screen, seen small and without its edges' bars and borders, stands out from its
    /// commonest colour.
    static func isUseful(_ pixels: [UInt8], width: Int, height: Int) -> Bool {
        guard width >= 100, height >= 100 else { return false }
        var red: [Int] = [], green: [Int] = [], blue: [Int] = []
        for y in 14..<90 {
            for x in 10..<118 {
                let offset = ((y * height / 96) * width + x * width / 128) * 4
                blue.append(Int(pixels[offset])); green.append(Int(pixels[offset + 1])); red.append(Int(pixels[offset + 2]))
            }
        }
        let middle = red.count / 2
        let baseline = (red.sorted()[middle], green.sorted()[middle], blue.sorted()[middle])
        let foreground = red.indices.filter {
            max(abs(red[$0] - baseline.0), abs(green[$0] - baseline.1), abs(blue[$0] - baseline.2)) >= 48
        }.count
        return foreground >= max(6, red.count / 300)
    }
}

/// A terminal's live view, as Noodle Computer's `TerminalSurface.picture` draws it on the Mac: its last screenful of
/// plain text, light on black, at twice its size in points. Its font is Spleen's 8x16, built in.
enum TerminalPicture {
    static let scale = 2, margin = 10

    static func draw(_ output: Data) -> DesktopSurfaceConnection.Frame {
        let (columns, rows) = (TerminalSurface.columns, TerminalSurface.rows)
        let width = (columns * 8 + margin * 2) * scale, height = (rows * 16 + margin * 2) * scale
        var codes = [UInt32](repeating: 32, count: columns * rows)
        for (row, line) in TerminalSurface.screen(output).enumerated() {
            for (column, scalar) in line.unicodeScalars.prefix(columns).enumerated() { codes[row * columns + column] = scalar.value }
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBufferPointer { nc_terminal_draw(codes, Int32(columns), Int32(rows), $0.baseAddress, Int32(width), Int32(margin * scale), Int32(scale)) }
        return DesktopSurfaceConnection.Frame(width: width, height: height, pixels: pixels, changed: true)
    }

    /// The picture's size in points, which a viewer's input is given in.
    static func points(of frame: DesktopSurfaceConnection.Frame) -> (Double, Double) {
        (Double(frame.width / scale), Double(frame.height / scale))
    }
}
