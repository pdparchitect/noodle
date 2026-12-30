// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFoundation
import AppKit
import XCTest

@testable import AppletService
@testable import NoodleApplet

final class RecordingTests: XCTestCase {
    /// The recorder as a session makes it, with this Mac's encoder.
    @MainActor private func recorder(_ url: URL, size: CGSize, film: NoodletFilm? = nil) throws -> NoodletRecorder {
        NoodletRecorder(url: url, film: film, writer: try AppletVideoWriter(url: url, size: size, filmed: film != nil))
    }

    /// A capture that costs about as much as a real noodlet screenshot, so the test measures the
    /// cadence the recorder keeps rather than the speed of a trivial image.
    @MainActor private func record(
        snapshotCost: Duration, duration: Double, size: CGSize = CGSize(width: 320, height: 200)
    ) async throws -> [CMTime] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).mp4")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let image = try await Self.filled(size)
        let recording = try recorder(url, size: size)
        recording.start(
            picture: {
                try await Task.sleep(for: snapshotCost)
                return image
            }, duration: duration)
        try await Task.sleep(for: .milliseconds(Int(duration * 1000) + 400))
        try await recording.finish()
        let asset = AVURLAsset(url: url)
        let loaded = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(loaded.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            if sample.presentationTimeStamp.isNumeric { times.append(sample.presentationTimeStamp) }
        }
        return times.sorted { $0.seconds < $1.seconds }
    }

    /// The recorder used to sleep a fixed interval *after* each capture, so the cost of the
    /// snapshot came off the frame rate and a 20 ms capture recorded at about ten uneven frames a
    /// second. Waiting for the remainder of the slot instead is arithmetic, not a matter of how
    /// fast the machine running this test is.
    func testTheCostOfASnapshotDoesNotComeOffTheFrameRate() {
        let rate = Int64(NoodletRecorder.framesPerSecond)
        // A capture well inside one frame keeps every slot.
        for slot in Int64(0)..<10 {
            let elapsed = Double(slot) / Double(rate) + 0.020
            XCTAssertEqual(NoodletRecorder.slot(after: slot, elapsed: elapsed), slot + 1)
        }
        // One that overruns skips to the next slot that has not passed, rather than falling
        // further behind on every frame.
        XCTAssertEqual(NoodletRecorder.slot(after: 0, elapsed: 0.050), 2)
        XCTAssertEqual(NoodletRecorder.slot(after: 2, elapsed: 0.117), 4)
        // A capture slower than the whole recording still advances.
        XCTAssertGreaterThan(NoodletRecorder.slot(after: 5, elapsed: 0.0), 5)
    }

    /// Frames have to land on the frame grid: irregular presentation times judder on playback even
    /// when the average rate is high enough. Timestamps used to come from the clock, so they never
    /// did. How many frames a machine manages varies; where each one lands does not.
    @MainActor func testEveryFrameLandsOnTheFrameGrid() async throws {
        let times = try await record(snapshotCost: .milliseconds(5), duration: 1.0)
        XCTAssertFalse(times.isEmpty)
        for time in times {
            let slots = time.seconds * Double(NoodletRecorder.framesPerSecond)
            XCTAssertEqual(
                slots, slots.rounded(), accuracy: 0.001,
                "A frame is \(time.value)/\(time.timescale), which is not a whole frame.")
        }
        XCTAssertEqual(Set(times.map(\.seconds)).count, times.count, "A frame time repeats.")
    }

    /// Filmed, every frame goes in at its own time and shows the page at that time, even when a
    /// capture takes longer than a frame lasts: recorded as the page ran, such a capture lost
    /// every other slot, and what moved jumped. The picture also stays the right way up.
    @MainActor func testAFilmKeepsEveryFrameHoweverSlowTheCapture() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).mp4")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let size = CGSize(width: 320, height: 200)
        var position = 0, began = 0, ended = 0
        let film = NoodletFilm(
            begin: { _ in began += 1; return true }, advance: { position += 1 }, end: { ended += 1 })
        let recording = try recorder(url, size: size, film: film)
        recording.start(
            picture: {
                try await Task.sleep(for: .milliseconds(45))
                return try await .drawn(Self.bar(at: position * 6, in: size))
            }, duration: 1.0)
        // Stopped once its time is up, it still films the frames it owes.
        try await Task.sleep(for: .milliseconds(1050))
        try await recording.finish()
        XCTAssertEqual(began, 1)
        XCTAssertEqual(ended, 1, "The page did not get its own clock back.")
        // The bar is in the top half of the page only.
        let frames = try await RecordingSmoothnessTests.frames(url, rows: [50, 150])
        XCTAssertEqual(frames.count, 30)
        for (index, frame) in frames.enumerated() {
            XCTAssertEqual(frame.time, CMTime(value: CMTimeValue(index), timescale: NoodletRecorder.framesPerSecond))
            XCTAssertEqual(Double(frame.positions[0]), Double(index * 6), accuracy: 1, "Frame \(index) shows another time.")
            XCTAssertEqual(frame.positions[1], -1, "Frame \(index) is upside down.")
        }
    }

    /// A film never runs the page ahead of real time, so its sound stays with its picture, and a
    /// film that fell behind goes straight on to its next frame.
    func testAFilmWaitsForRealTimeButNeverForAFrameThatIsLate() {
        XCTAssertEqual(NoodletRecorder.wait(before: 0, elapsed: 0), 0)
        XCTAssertEqual(NoodletRecorder.wait(before: 30, elapsed: 0.25), 0.75, accuracy: 0.0001)
        XCTAssertEqual(NoodletRecorder.wait(before: 3, elapsed: 0.5), 0)
    }

    /// Sound goes where it was heard: a noodlet that starts playing half a second into the
    /// recording must not have its sound pulled back to the start of the video.
    @MainActor func testSoundLandsInTheVideoWhereItWasHeard() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).mp4")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let size = CGSize(width: 320, height: 200)
        let image = try await Self.filled(size)
        let recording = try recorder(url, size: size)
        recording.start(picture: { image }, duration: 1.0)
        let rate = Int(NoodletRecorder.audioRate)
        var tone: [Int16] = []
        for frame in 0..<(rate / 4) {
            let value = Int16(sin(Double(frame) * 2 * .pi * 440 / Double(rate)) * 16000)
            tone += [value, value]
        }
        recording.appendAudio(tone, at: 0.5)
        try await Task.sleep(for: .milliseconds(1400))
        try await recording.finish()
        let levels = try await Self.levels(url)
        XCTAssertLessThan(levels(0.05, 0.4), 0.01, "Sound before the noodlet played it.")
        XCTAssertGreaterThan(levels(0.55, 0.7), 0.2, "The noodlet's sound is missing.")
        XCTAssertLessThan(levels(0.8, 0.95), 0.01, "Sound after the noodlet stopped.")
    }

    /// A noodlet that made no sound still records a video, without a soundtrack.
    @MainActor func testARecordingWithoutSoundHasNoSoundtrack() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).mp4")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let size = CGSize(width: 320, height: 200)
        let recording = try recorder(url, size: size)
        let image = try await Self.filled(size)
        recording.start(picture: { image }, duration: 0.3)
        try await Task.sleep(for: .milliseconds(600))
        try await recording.finish()
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertEqual(audio.count, 0)
    }

    /// A busy picture, like rain in a game, needs bits to stay sharp; 0.2 bits a pixel left fast motion
    /// blocky. How much of the budget the encoder spends depends on how many frames the machine
    /// manages, so the budget itself is checked.
    func testABusyPictureGetsEnoughBitsToStaySharp() {
        let rate = NoodletRecorder.bitRate(width: 900, height: 620)
        // 0.4 bits a pixel at 30 frames a second is 6.7 Mbps here; 0.2 is 3.3.
        XCTAssertGreaterThan(rate, 5_000_000, "The video gets \(rate) bits a second.")
    }

    private static func filled(_ size: CGSize) async throws -> NoodletPicture {
        let context = Self.canvas(size)
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.7, blue: 0.75, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        return try await .drawn(context.makeImage()!)
    }

    private static func canvas(_ size: CGSize) -> CGContext {
        CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
    }

    /// A black page with a white bar 20 pixels wide `x` pixels from the left, in its top half.
    private static func bar(at x: Int, in size: CGSize) -> CGImage {
        let context = Self.canvas(size)
        context.setFillColor(.black)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(.white)
        context.fill(CGRect(x: CGFloat(x), y: size.height / 2, width: 20, height: size.height / 2))
        return context.makeImage()!
    }

    /// The root mean square of the recording's first channel between two times, in full scale.
    static func levels(_ url: URL) async throws -> (Double, Double) -> Double {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first, "The recording has no soundtrack.")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: NoodletRecorder.audioRate, AVNumberOfChannelsKey: 2,
            ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var data = Data(count: CMBlockBufferGetDataLength(block))
            data.withUnsafeMutableBytes {
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            data.withUnsafeBytes { samples += $0.bindMemory(to: Float.self) }
        }
        return { from, to in
            let first = Int(from * NoodletRecorder.audioRate), last = Int(to * NoodletRecorder.audioRate)
            guard last * 2 <= samples.count, first < last else { return -1 }
            var sum = 0.0
            for frame in first..<last { sum += Double(samples[frame * 2] * samples[frame * 2]) }
            return (sum / Double(last - first)).squareRoot()
        }
    }
}
