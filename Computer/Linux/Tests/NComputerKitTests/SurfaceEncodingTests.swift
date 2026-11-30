import ComputerBridge
import Foundation
import XCTest
@testable import NComputerKit

/// What ncomputerd sends a live view and a preview: H.264 in the form Noodle Computer's own encoder gives the
/// Mac's viewers, parameter sets apart and each NAL unit with its length before it, and JPEG stills.
final class SurfaceEncodingTests: XCTestCase {
    /// openh264 writes NAL units with start codes; viewers take parameter sets apart and the rest length-prefixed.
    func testAnnexBBecomesParameterSetsAndALengthPrefixedSample() {
        let sps = Data([0x67, 1, 2]), pps = Data([0x68, 3]), slice = Data([0x65, 9, 9, 9])
        let stream = Data([0, 0, 0, 1]) + sps + Data([0, 0, 1]) + pps + Data([0, 0, 0, 1]) + slice
        let split = H264Frame(annexB: stream, keyFrame: true)
        XCTAssertEqual(split.parameterSets, [sps, pps])
        XCTAssertEqual(split.sample, Data([0, 0, 0, 4]) + slice)
        XCTAssertTrue(split.keyFrame)
    }

    func testItEncodesADesktopsPictureAndOnlyWhatChangesAfterwards() throws {
        let width = 320, height = 200
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height { for x in 0..<width { pixels[(y * width + x) * 4] = UInt8(x % 256); pixels[(y * width + x) * 4 + 1] = UInt8(y) } }
        let encoder = try H264Encoder(width: width, height: height, fps: 30, bitRate: 2_000_000)
        let first = try XCTUnwrap(try encoder.encode(pixels, stride: width * 4, keyFrame: true, at: 0))
        XCTAssertTrue(first.keyFrame)
        XCTAssertEqual(first.parameterSets.map { $0.first.map { $0 & 0x1f } }, [7, 8], "SPS then PPS")
        XCTAssertGreaterThan(first.sample.count, 4)
        let second = try encoder.encode(pixels, stride: width * 4, keyFrame: false, at: 0.033)
        if let second {
            XCTAssertFalse(second.keyFrame)
            XCTAssertEqual(second.parameterSets, [])
            XCTAssertLessThan(second.sample.count, first.sample.count, "An unchanged picture costs little")
        }
        let asked = try XCTUnwrap(try encoder.encode(pixels, stride: width * 4, keyFrame: true, at: 0.066))
        XCTAssertTrue(asked.keyFrame, "A viewer that joins gets a key frame when it asks")
    }

    func testAPreviewIsAJPEG() throws {
        let pixels = [UInt8](repeating: 200, count: 64 * 48 * 4)
        let jpeg = try XCTUnwrap(JPEG.encode(pixels, width: 64, height: 48, stride: 64 * 4, quality: 90))
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(Array(jpeg.suffix(2)), [0xFF, 0xD9])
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
