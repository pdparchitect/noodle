import CSurfaceEncoding
import ComputerBridge
import ComputerContainers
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

/// A Desktop's card, as Noodle Computer's `ComputerPreviewSnapshot` makes it on the Mac: a picture only once the
/// screen shows something, waiting up to eight seconds for one, as just after the desktop started.
enum PreviewPicture {
    static func capture(_ surface: DesktopSurfaceConnection) async -> Data? {
        let deadline = ContinuousClock.now + .seconds(8)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if let frame = try? await surface.frame(), isUseful(frame.pixels, width: frame.width, height: frame.height),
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
