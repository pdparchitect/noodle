// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CSurfaceRecording
import Foundation
import SurfaceEncoding

/// A recording as an MP4 file, written on Linux without patent-licensed codecs: H.264 through Cisco's OpenH264, as
/// live views are, and the sound as Opus. Frames are encoded as they come into a file beside the recording; the sound
/// comes once at the end, and then the MP4 is written with its index first, so it plays while it downloads. Kept to
/// one thread of work at a time by its caller.
public final class MP4Writer: @unchecked Sendable {
    private struct Sample {
        let offset: UInt64
        let size: Int
        /// In frames for the picture, and in samples for the sound.
        let time: Int64
        let key: Bool
    }

    private let url: URL
    private let media: URL
    private let output: FileHandle
    private let encoder: H264Encoder
    private let width: Int, height: Int
    private let framesPerSecond: Int32
    private var written: UInt64 = 0
    private var parameterSets: [Data] = []
    private var video: [Sample] = []

    /// `width` and `height` are made even, as H.264 takes them.
    public init(url: URL, width: Int, height: Int, framesPerSecond: Int32, bitRate: Int) throws {
        self.url = url
        self.width = max(2, width & ~1)
        self.height = max(2, height & ~1)
        self.framesPerSecond = framesPerSecond
        encoder = try H264Encoder(width: self.width, height: self.height, fps: Int(framesPerSecond), bitRate: bitRate)
        media = url.appendingPathExtension("media")
        guard FileManager.default.createFile(atPath: media.path, contents: nil) else {
            throw SurfaceEncodingError("Cannot write \(media.path).")
        }
        output = try FileHandle(forWritingTo: media)
    }

    /// Encodes a picture of BGRX pixels as frame `frame`, cut or filled with black to the recording's size. A key
    /// frame comes every two seconds, so a player can seek.
    public func append(_ pixels: [UInt8], stride: Int, width: Int, height: Int, at frame: Int64) throws {
        var picture = pixels, rowBytes = stride
        if width != self.width || height != self.height || stride != self.width * 4 {
            let row = self.width * 4
            picture = [UInt8](repeating: 0, count: row * self.height)
            let copy = min(width, self.width) * 4
            for y in 0..<min(height, self.height) {
                picture[(y * row)..<(y * row + copy)] = pixels[(y * stride)..<(y * stride + copy)]
            }
            rowBytes = row
        }
        let key = video.isEmpty || frame - (video.last(where: { $0.key })?.time ?? 0) >= Int64(framesPerSecond) * 2
        guard let encoded = try encoder.encode(picture, stride: rowBytes, keyFrame: key, at: Double(frame) / Double(framesPerSecond))
        else { return }
        if parameterSets.isEmpty { parameterSets = encoded.parameterSets }
        guard !parameterSets.isEmpty else { return }
        try write(encoded.sample)
        video.append(Sample(offset: written - UInt64(encoded.sample.count), size: encoded.sample.count, time: frame, key: encoded.keyFrame))
    }

    /// Adds `sound`, interleaved 16-bit stereo at 48 kHz from the first frame, as Opus, and writes the MP4.
    public func finish(sound: [Int16]) throws {
        defer { try? FileManager.default.removeItem(at: media) }
        guard !video.isEmpty else {
            try? output.close()
            throw SurfaceEncodingError("No video frames were encoded.")
        }
        var audio: [Sample] = [], preSkip: Int32 = 0
        if !sound.isEmpty {
            guard let opus = nr_opus_open(128_000, &preSkip) else { throw SurfaceEncodingError("Cannot encode the sound.") }
            defer { nr_opus_close(opus) }
            var packet = [UInt8](repeating: 0, count: 4000), frame = [Int16](repeating: 0, count: 960 * 2)
            for start in stride(from: 0, to: sound.count, by: frame.count) {
                let end = min(start + frame.count, sound.count)
                frame.replaceSubrange(0..<(end - start), with: sound[start..<end])
                if end - start < frame.count { frame.replaceSubrange((end - start)..<frame.count, with: repeatElement(0, count: frame.count - end + start)) }
                let length = nr_opus_encode(opus, frame, &packet, Int32(packet.count))
                guard length > 0 else { throw SurfaceEncodingError("Cannot encode the sound.") }
                try write(Data(packet[0..<Int(length)]))
                audio.append(Sample(offset: written - UInt64(length), size: Int(length), time: Int64(audio.count) * 960, key: true))
            }
        }
        try output.close()

        // The index first: its size does not depend on where the samples start, so it is made once to measure it and
        // again with their offsets.
        let type = box("ftyp", Data("isom".utf8) + uint32(512) + Data("isomiso2avc1mp41".utf8))
        let measure = movie(audio: audio, preSkip: Int(preSkip), base: 0)
        let base = UInt64(type.count + measure.count + 16)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw SurfaceEncodingError("Cannot write \(url.path).") }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.write(contentsOf: type + movie(audio: audio, preSkip: Int(preSkip), base: base))
        try file.write(contentsOf: uint32(1) + Data("mdat".utf8) + uint64(written + 16))
        let input = try FileHandle(forReadingFrom: media)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try file.write(contentsOf: chunk) }
    }

    public func cancel() {
        try? output.close()
        try? FileManager.default.removeItem(at: media)
    }

    private func write(_ data: Data) throws {
        try output.write(contentsOf: data)
        written += UInt64(data.count)
    }

    // MARK: The index, as ISO/IEC 14496-12 lays it out.

    private func movie(audio: [Sample], preSkip: Int, base: UInt64) -> Data {
        let frames = (video.last?.time ?? 0) + 1
        let videoMilliseconds = UInt32(frames * 1000 / Int64(framesPerSecond))
        let audioMilliseconds = UInt32(Int64(audio.count) * 960 * 1000 / 48000)
        var tracks = track(1, handler: "vide", duration: videoMilliseconds, timescale: UInt32(framesPerSecond),
                           length: UInt32(frames), header: videoHeader(), entry: videoEntry(), samples: video, base: base,
                           deltas: zip(video, video.dropFirst().map(\.time) + [frames]).map { UInt32($1 - $0.time) },
                           sync: video.enumerated().filter(\.element.key).map { UInt32($0.offset + 1) })
        if !audio.isEmpty {
            tracks += track(2, handler: "soun", duration: audioMilliseconds, timescale: 48000, length: UInt32(audio.count * 960),
                            header: fullBox("smhd", 0, 0, Data(count: 4)), entry: opusEntry(preSkip: preSkip), samples: audio,
                            base: base, deltas: audio.map { _ in 960 }, sync: nil)
        }
        let header = fullBox("mvhd", 0, 0, join([uint32(0), uint32(0), uint32(1000), uint32(max(videoMilliseconds, audioMilliseconds)),
                                                  uint32(0x0001_0000), uint16(0x0100), Data(count: 10), matrix, Data(count: 24),
                                                  uint32(audio.isEmpty ? 2 : 3)]))
        return box("moov", header + tracks)
    }

    private func track(_ id: UInt32, handler: String, duration: UInt32, timescale: UInt32, length: UInt32, header: Data,
                       entry: Data, samples: [Sample], base: UInt64, deltas: [UInt32], sync: [UInt32]?) -> Data {
        let sound = handler == "soun"
        let size: (UInt32, UInt32) = sound ? (0, 0) : (UInt32(width) << 16, UInt32(height) << 16)
        let trackHeader = fullBox("tkhd", 0, 3, join([uint32(0), uint32(0), uint32(id), uint32(0), uint32(duration), Data(count: 8),
                                                      uint16(0), uint16(sound ? 1 : 0), uint16(sound ? 0x0100 : 0), uint16(0), matrix,
                                                      uint32(size.0), uint32(size.1)]))
        let mediaHeader = fullBox("mdhd", 0, 0, join([uint32(0), uint32(0), uint32(timescale), uint32(length), uint16(0x55C4), uint16(0)]))
        let name = sound ? "SoundHandler" : "VideoHandler"
        let handlerBox = fullBox("hdlr", 0, 0, join([uint32(0), Data(handler.utf8), Data(count: 12), Data(name.utf8), Data([0])]))
        let references = box("dinf", fullBox("dref", 0, 0, uint32(1) + fullBox("url ", 0, 1, Data())))
        var runs: [(count: UInt32, delta: UInt32)] = []
        for delta in deltas {
            if let last = runs.last, last.delta == delta { runs[runs.count - 1].count += 1 } else { runs.append((1, delta)) }
        }
        var table = fullBox("stsd", 0, 0, uint32(1) + entry)
        table += fullBox("stts", 0, 0, join([uint32(UInt32(runs.count))] + runs.flatMap { [uint32($0.count), uint32($0.delta)] }))
        if let sync { table += fullBox("stss", 0, 0, join([uint32(UInt32(sync.count))] + sync.map { uint32($0) })) }
        table += fullBox("stsc", 0, 0, join([uint32(1), uint32(1), uint32(1), uint32(1)]))
        table += fullBox("stsz", 0, 0, join([uint32(0), uint32(UInt32(samples.count))] + samples.map { uint32(UInt32($0.size)) }))
        table += fullBox("co64", 0, 0, join([uint32(UInt32(samples.count))] + samples.map { uint64(base + $0.offset) }))
        let media = box("mdia", mediaHeader + handlerBox + box("minf", header + references + box("stbl", table)))
        return box("trak", trackHeader + media)
    }

    private func videoHeader() -> Data { fullBox("vmhd", 0, 1, Data(count: 8)) }

    /// The picture's sample entry, with its parameter sets as an AVC decoder configuration record.
    private func videoEntry() -> Data {
        let sps = parameterSets.first { $0.first.map { $0 & 0x1f } == 7 } ?? Data([0x67, 0x42, 0, 0x1f])
        let pps = parameterSets.filter { $0.first.map { $0 & 0x1f } == 8 }
        var configuration = Data([1, sps[sps.startIndex + 1], sps[sps.startIndex + 2], sps[sps.startIndex + 3], 0xFF, 0xE1])
        configuration += join([uint16(UInt16(sps.count)), sps, Data([UInt8(pps.count)])])
        for set in pps { configuration += uint16(UInt16(set.count)) + set }
        return box("avc1", join([Data(count: 6), uint16(1), Data(count: 16), uint16(UInt16(width)), uint16(UInt16(height)),
                                 uint32(0x0048_0000), uint32(0x0048_0000), uint32(0), uint16(1), Data(count: 32), uint16(0x0018),
                                 uint16(0xFFFF), box("avcC", configuration)]))
    }

    /// The sound's sample entry, as Opus in ISO BMFF lays it out.
    private func opusEntry(preSkip: Int) -> Data {
        let opus = join([Data([0, 2]), uint16(UInt16(preSkip)), uint32(48000), uint16(0), Data([0])])
        return box("Opus", join([Data(count: 6), uint16(1), Data(count: 8), uint16(2), uint16(16), uint16(0), uint16(0),
                                 uint32(48000 << 16), box("dOps", opus)]))
    }

    private var matrix: Data {
        join([UInt32(0x0001_0000), 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000].map { uint32($0) })
    }

    private func join(_ parts: [Data]) -> Data { parts.reduce(into: Data()) { $0.append($1) } }

    private func box(_ type: String, _ payload: Data) -> Data { uint32(UInt32(payload.count + 8)) + Data(type.utf8) + payload }

    private func fullBox(_ type: String, _ version: UInt8, _ flags: UInt32, _ payload: Data) -> Data {
        box(type, Data([version, UInt8(flags >> 16 & 0xFF), UInt8(flags >> 8 & 0xFF), UInt8(flags & 0xFF)]) + payload)
    }

    private func uint16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private func uint32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private func uint64(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
}
