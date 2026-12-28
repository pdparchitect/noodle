// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CZlib)
import CZlib
import Foundation

extension NoodletPicture {
    /// The picture as a PNG, with its alpha straightened.
    public func png() throws -> Data {
        guard width > 0, height > 0, stride >= width * 4, pixels.count >= stride * (height - 1) + width * 4 else {
            throw AppletError("The \(AppletFormat.noun)'s picture is incomplete.")
        }
        // Each row starts with its filter, none.
        var rows = [UInt8](repeating: 0, count: (width * 4 + 1) * height)
        pixels.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            for y in 0..<height {
                var at = y * (width * 4 + 1) + 1
                for x in 0..<width {
                    let pixel = y * stride + x * 4
                    let (b, g, r, a) = (source[pixel], source[pixel + 1], source[pixel + 2], source[pixel + 3])
                    func straight(_ channel: UInt8) -> UInt8 {
                        a == 0 ? 0 : UInt8(min(255, (Int(channel) * 255 + Int(a) / 2) / Int(a)))
                    }
                    rows[at] = straight(r); rows[at + 1] = straight(g); rows[at + 2] = straight(b); rows[at + 3] = a
                    at += 4
                }
            }
        }
        var compressed = [UInt8](repeating: 0, count: Int(compressBound(uLong(rows.count))))
        var length = uLongf(compressed.count)
        guard compress2(&compressed, &length, rows, uLong(rows.count), Z_DEFAULT_COMPRESSION) == Z_OK else {
            throw AppletError("The \(AppletFormat.noun)'s picture could not be compressed.")
        }
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        func chunk(_ type: String, _ body: [UInt8]) {
            let named = Array(type.utf8) + body
            png.append(contentsOf: Self.bigEndian(UInt32(body.count)))
            png.append(contentsOf: named)
            png.append(contentsOf: Self.bigEndian(UInt32(crc32(0, named, uInt(named.count)))))
        }
        // Eight bits a channel, RGBA, no interlacing.
        chunk("IHDR", Self.bigEndian(UInt32(width)) + Self.bigEndian(UInt32(height)) + [8, 6, 0, 0, 0])
        chunk("IDAT", Array(compressed[..<Int(length)]))
        chunk("IEND", [])
        return png
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }
}
#endif
