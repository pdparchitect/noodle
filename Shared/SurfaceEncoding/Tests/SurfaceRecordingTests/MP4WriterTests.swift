// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import SurfaceEncoding
import SurfaceRecording
import XCTest

/// A recording as an MP4 any player opens: H.264 through Cisco's OpenH264 and the sound as Opus, both free of patent
/// licences to write, each sample where the file's tables say it is.
final class MP4WriterTests: XCTestCase {
    /// One box: its type, where its payload starts and its payload.
    private struct Box { let type: String; let payload: Data }

    private func boxes(_ data: Data) -> [Box] {
        var found: [Box] = [], index = data.startIndex
        while index + 8 <= data.endIndex {
            var size = Int(data[index..<index + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            let type = String(decoding: data[index + 4..<index + 8], as: UTF8.self)
            var header = 8
            if size == 1 {
                size = Int(data[index + 8..<index + 16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
                header = 16
            }
            guard size >= header, index + size <= data.endIndex else { break }
            found.append(Box(type: type, payload: data[index + header..<index + size]))
            index += size
        }
        return found
    }

    private func child(_ box: Box, _ path: String...) -> Box? {
        var current: Box? = box
        for type in path { current = current.flatMap { boxes($0.payload).first { $0.type == type } } }
        return current
    }

    private func uint32(_ data: Data, _ at: Int) -> Int {
        Int(data[data.startIndex + at..<data.startIndex + at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    }

    @MainActor func testARecordingIsAnMP4WithItsPictureAndSoundWhereItsTablesSay() throws {
        guard let path = ProcessInfo.processInfo.environment["OPENH264"] else {
            throw XCTSkip("Set OPENH264 to Cisco's libopenh264 \(OpenH264.version) to encode.")
        }
        try OpenH264(data: FileManager.default.temporaryDirectory, allowed: true, download: nil, service: "nappletd")
            .load(URL(fileURLWithPath: path))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let (width, height) = (320, 200)
        let writer = try MP4Writer(url: url, width: width, height: height, framesPerSecond: 30, bitRate: 2_000_000)
        for frame in 0..<10 {
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height { for x in 0..<width { pixels[(y * width + x) * 4] = UInt8((x + frame * 8) % 256) } }
            try writer.append(pixels, stride: width * 4, width: width, height: height, at: Int64(frame))
        }
        // A third of a second of a tone, which ten frames at 30 a second last.
        let sound = (0..<16000).flatMap { index -> [Int16] in
            let value = Int16(sin(Double(index) * 2 * .pi * 440 / 48000) * 8000)
            return [value, value]
        }
        try writer.finish(sound: sound)

        let file = try Data(contentsOf: url)
        let top = boxes(file)
        XCTAssertEqual(top.map(\.type), ["ftyp", "moov", "mdat"])
        let moov = try XCTUnwrap(top.first { $0.type == "moov" }), mdat = try XCTUnwrap(top.last)
        let tracks = boxes(moov.payload).filter { $0.type == "trak" }
        XCTAssertEqual(tracks.count, 2)

        let video = try XCTUnwrap(tracks.first { child($0, "mdia", "hdlr").map { String(decoding: $0.payload.dropFirst(8).prefix(4), as: UTF8.self) } == "vide" })
        let videoTable = try XCTUnwrap(child(video, "mdia", "minf", "stbl"))
        let sampleEntry = try XCTUnwrap(child(videoTable, "stsd")).payload.dropFirst(8)
        XCTAssertEqual(String(decoding: sampleEntry.dropFirst(4).prefix(4), as: UTF8.self), "avc1")
        XCTAssertNotNil(sampleEntry.range(of: Data("avcC".utf8)), "With the picture's parameter sets")
        let sizes = try XCTUnwrap(child(videoTable, "stsz")).payload
        XCTAssertEqual(uint32(sizes, 8), 10, "Every frame")
        XCTAssertEqual(uint32(try XCTUnwrap(child(videoTable, "stss")).payload, 4), 1, "One key frame, the first")

        // The first frame is where the table says, in mdat, as length-prefixed NAL units.
        let offsets = try XCTUnwrap(child(videoTable, "co64")).payload
        let first = Int(offsets[offsets.startIndex + 8..<offsets.startIndex + 16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        let mdatStart = file.count - mdat.payload.count
        XCTAssertGreaterThanOrEqual(first, mdatStart)
        XCTAssertLessThanOrEqual(uint32(file, first) + 4, uint32(sizes, 12))
        XCTAssertTrue([5, 6].contains(file[first + 4] & 0x1f), "A key frame's slice, or what describes it")

        let audio = try XCTUnwrap(tracks.first { $0.payload != video.payload })
        let audioTable = try XCTUnwrap(child(audio, "mdia", "minf", "stbl"))
        let audioEntry = try XCTUnwrap(child(audioTable, "stsd")).payload.dropFirst(8)
        XCTAssertEqual(String(decoding: audioEntry.dropFirst(4).prefix(4), as: UTF8.self), "Opus")
        XCTAssertNotNil(audioEntry.range(of: Data("dOps".utf8)))
        XCTAssertEqual(uint32(try XCTUnwrap(child(audioTable, "stsz")).payload, 8), 17, "16,000 samples in frames of 960")
    }
}
