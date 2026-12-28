// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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

    @MainActor func testOpenH264TurnedOffIsNeitherDownloadedNorUsed() async throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: data) }
        let codec = OpenH264(data: data, allowed: false,
                             download: .init(url: data.appendingPathComponent("nowhere.bz2"), sha256: String(repeating: "0", count: 64)))
        do {
            try await codec.ready()
            XCTFail("Turned off, it is not ready")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "Live views are off on this machine: ncomputerd.yaml has openh264: false, which keeps ncomputerd from downloading and using Cisco's OpenH264.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: codec.file.path))
    }

    /// Only the file whose checksum Cisco publishes is kept: anything else is thrown away and never loaded.
    @MainActor func testADownloadThatIsNotCiscosIsThrownAway() async throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: data) }
        let impostor = data.appendingPathComponent("libopenh264.so")
        try Data("not Cisco's".utf8).write(to: impostor)
        let packed = Process()
        packed.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        packed.arguments = ["bzip2", "-k", impostor.path]
        try packed.run()
        packed.waitUntilExit()
        XCTAssertEqual(packed.terminationStatus, 0)
        let codec = OpenH264(data: data, allowed: true,
                             download: .init(url: data.appendingPathComponent("libopenh264.so.bz2"), sha256: String(repeating: "0", count: 64)))
        do {
            try await codec.fetch()
            XCTFail("A file that is not Cisco's is refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The OpenH264 download did not match the checksum Cisco publishes, so ncomputerd did not use it.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: codec.file.path))
    }

    @MainActor func testAFileThatIsNotTheLibraryIsNotLoaded() throws {
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".so")
        try Data("junk".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        XCTAssertThrowsError(try OpenH264.load(junk)) {
            XCTAssertEqual($0.localizedDescription, "ncomputerd could not load Cisco's OpenH264 from \(junk.path).")
        }
    }

    @MainActor func testItEncodesADesktopsPictureAndOnlyWhatChangesAfterwards() throws {
        _ = try ciscosOpenH264()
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
    /// Live views' codec, loaded from Cisco's own build as ncomputerd downloads it, named by NCOMPUTERD_OPENH264: CI
    /// fetches it before the tests, which never reach the network themselves. Without it, what needs it is skipped.
    @MainActor func ciscosOpenH264() throws -> OpenH264 {
        guard let path = ProcessInfo.processInfo.environment["NCOMPUTERD_OPENH264"] else {
            throw XCTSkip("Set NCOMPUTERD_OPENH264 to Cisco's libopenh264 \(OpenH264.version) to encode.")
        }
        try OpenH264.load(URL(fileURLWithPath: path))
        return OpenH264(data: FileManager.default.temporaryDirectory, allowed: true, download: nil)
    }
}
