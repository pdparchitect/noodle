// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
import SurfaceEncoding
import XCTest
@testable import NComputerKit

/// The cards and terminal pictures ncomputerd makes of a computer's screen.
final class SurfaceEncodingTests: XCTestCase {
    /// As on the Mac: a card is at most 1440 pixels across and 512,000 bytes, made smaller until it fits.
    func testACardIsMadeSmallEnoughToSend() throws {
        let (width, height) = (1920, 1080)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        // Noise in four-pixel blocks: busier than any desktop, too much for one at full size.
        for y in 0..<height {
            for x in 0..<width {
                var seed = UInt32(truncatingIfNeeded: (y / 4) &* 7919 &+ (x / 4) &* 104_729)
                seed = seed &* 1_103_515_245 &+ 12_345
                for channel in 0..<3 { pixels[(y * width + x) * 4 + channel] = UInt8(truncatingIfNeeded: seed >> (8 + channel * 5)) }
            }
        }
        let card = try XCTUnwrap(PreviewPicture.card(pixels, width: width, height: height), "A busy screen still gets a card")
        XCTAssertLessThanOrEqual(card.count, 512_000)
        let size = try XCTUnwrap(Self.jpegSize(card))
        XCTAssertLessThanOrEqual(max(size.width, size.height), 1440)
        XCTAssertEqual(Double(size.width) / Double(size.height), 16.0 / 9.0, accuracy: 0.01)

        let calm = [UInt8](repeating: 90, count: width * height * 4)
        let whole = try XCTUnwrap(PreviewPicture.card(calm, width: width, height: height))
        XCTAssertEqual(try XCTUnwrap(Self.jpegSize(whole)).width, 1440, "The largest size that fits")
    }

    /// A JPEG's size, from its frame header.
    private static func jpegSize(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        var index = 2
        while index + 9 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1], length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if (0xC0...0xC2).contains(marker) {
                return (Int(bytes[index + 7]) << 8 | Int(bytes[index + 8]), Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]))
            }
            index += 2 + length
        }
        return nil
    }

    /// As on the Mac: a picture only once the screen shows something, not while it is still black after a start.
    func testAPreviewWaitsForAScreenThatShowsSomething() {
        let (width, height) = (640, 400)
        let black = [UInt8](repeating: 0, count: width * height * 4)
        XCTAssertFalse(PreviewPicture.isUseful(black, width: width, height: height))
        var drawn = black
        for y in 150..<250 { for x in 100..<540 where (x / 8) % 2 == 0 { drawn[(y * width + x) * 4 + 1] = 220 } }
        XCTAssertTrue(PreviewPicture.isUseful(drawn, width: width, height: height))
        XCTAssertFalse(PreviewPicture.isUseful(drawn, width: 90, height: 90), "Too small to show")
    }

    /// A terminal's live view is its last screenful drawn as text, light on black, as the Mac draws it, at twice its
    /// size in points.
    func testATerminalIsDrawnAsTextOnBlack() {
        let picture = TerminalPicture.draw(Data("A➜\r\n".utf8))
        XCTAssertEqual(picture.width, TerminalSurface.columns * 16 + 40)
        XCTAssertEqual(picture.height, TerminalSurface.rows * 32 + 40)
        let points = TerminalPicture.points(of: picture)
        XCTAssertEqual(points.0, Double(picture.width) / 2)
        XCTAssertEqual(points.1, Double(picture.height) / 2)
        func lit(column: Int, row: Int) -> Int {
            var count = 0
            for y in 0..<32 {
                for x in 0..<16 {
                    let offset: Int = ((20 + row * 32 + y) * picture.width + 20 + column * 16 + x) * 4 + 1
                    if picture.pixels[offset] > 200 { count += 1 }
                }
            }
            return count
        }
        XCTAssertGreaterThan(lit(column: 0, row: 0), 40, "A")
        XCTAssertGreaterThan(lit(column: 1, row: 0), 10, "An arrow it has no glyph of, drawn as the nearest it has")
        XCTAssertEqual(lit(column: 5, row: 0), 0)
        XCTAssertEqual(lit(column: 0, row: 1), 0)
        XCTAssertEqual(Array(picture.pixels[0..<4]), [0, 0, 0, 0], "Black behind")
    }
}

extension XCTestCase {
    /// Live views' codec, loaded from Cisco's own build as ncomputerd downloads it, named by OPENH264: CI fetches it
    /// before the tests, which never reach the network themselves. Without it, what needs it is skipped.
    @MainActor func ciscosOpenH264() throws -> OpenH264 {
        guard let path = ProcessInfo.processInfo.environment["OPENH264"] else {
            throw XCTSkip("Set OPENH264 to Cisco's libopenh264 \(OpenH264.version) to encode.")
        }
        let codec = OpenH264(data: FileManager.default.temporaryDirectory, allowed: true, download: nil, service: "ncomputerd")
        try codec.load(URL(fileURLWithPath: path))
        return codec
    }
}
