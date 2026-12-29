// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFoundation
import AppletBridge
import AppletCore
import XCTest

@testable import NoodleApplet

/// Presenting a noodlet sets the picture and the short video its install page shows.
@MainActor final class PresentTests: XCTestCase {
    private var root: URL!, suite = "", defaults: UserDefaults!, library: AppletLibrary!, runtime: AppletRuntime!, session: AppletSession!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "Present." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        library = botLibrary(root: root, defaults: defaults)
        runtime = AppletRuntime(library: library, defaults: defaults)
        var open = AppletRequest(.open)
        open.path = try botNoodlet([
            "noodlet.json": try JSONEncoder().encode(NoodletManifest(title: "Bars")),
            "index.html": Data(RecordingSmoothnessTests.page.utf8),
        ], named: "Bars", owner: "author", root: root)
        open.owner = "author"
        open.mode = "background"
        open.width = 640
        open.height = 220
        let id = try await call(open).sessionID
        session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(id)])
    }
    override func tearDown() async throws {
        session?.stop()
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }
    @discardableResult private func call(_ request: AppletRequest) async throws -> AppletResponse {
        try await runtime.handle(request, identity: AppletBuildIdentity.current.noodleID).checked()
    }
    private var clip: URL { library.clip(of: session.package.key) }
    private var picture: URL { library.root.appendingPathComponent("Thumbnails/\(session.package.key).png") }

    func testItsVideoIsShortAndSilentAndFilmedAfterThePicture() async throws {
        let shown = try await call(AppletRequest(.present, sessionID: session.id))
        XCTAssertEqual(shown.mediaType, "image/png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: picture.path), "The picture does not wait for the video")
        XCTAssertNotNil(session.previewing)
        // Closing it straight away, as a bot that is done does, still leaves the whole video.
        try await call(AppletRequest(.close, sessionID: session.id))
        let video = AVURLAsset(url: clip)
        let length = try await video.load(.duration).seconds, sound = try await video.loadTracks(withMediaType: .audio)
        XCTAssertEqual(length, 5, accuracy: 0.5)
        XCTAssertTrue(sound.isEmpty)
        XCTAssertLessThan(try Data(contentsOf: clip).count, AppletRecording.clipSize)
        // Slow motion with every frame its own: the bars move 4 points a frame at full speed.
        let frames = try await RecordingSmoothnessTests.frames(clip, rows: RecordingSmoothnessTests.lanes.map(\.1)).map(\.positions)
        for (lane, (name, _)) in RecordingSmoothnessTests.lanes.enumerated() where name != "timer" {
            let steps = zip(frames, frames.dropFirst()).map { $1[lane] - $0[lane] }.filter { $0 > -300 }
            XCTAssertTrue(steps.allSatisfy { abs($0 - 2) <= 1 }, "\(name): \(steps)")
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: library.root.appendingPathComponent("Captures").path)
        XCTAssertTrue(left.allSatisfy { $0.hasSuffix(".png") }, "\(left)")
    }

    func testABotCanGiveItsOwnPictureAndVideo() async throws {
        var present = AppletRequest(.present, sessionID: session.id)
        present.picture = try Self.png(width: 30, height: 20)
        present.video = try await Self.video(seconds: 12, in: root)
        let shown = try await call(present)
        XCTAssertEqual([shown.width, shown.height], [30, 20])
        XCTAssertNil(session.previewing, "Nothing is filmed over it")
        XCTAssertEqual(NSBitmapImageRep(data: try Data(contentsOf: picture))?.pixelsWide, 30)
        let length = try await AVURLAsset(url: clip).load(.duration).seconds
        XCTAssertEqual(length, 10, accuracy: 0.2, "A long one is cut")
        // One that is no video changes nothing.
        let before = try (Data(contentsOf: clip), Data(contentsOf: picture))
        present.picture = try Self.png(width: 50, height: 50)
        present.video = Data([0, 0, 0, 24]) + Data("ftypmp42 and nothing else".utf8)
        do { try await call(present); XCTFail("Took a broken video") } catch {}
        XCTAssertEqual(try Data(contentsOf: clip), before.0)
        XCTAssertEqual(try Data(contentsOf: picture), before.1)
    }

    func testARecordingTakesOverFromIt() async throws {
        try await call(AppletRequest(.present, sessionID: session.id))
        var record = AppletRequest(.recordStart, sessionID: session.id)
        record.duration = 1
        try await call(record)
        XCTAssertNil(session.previewing)
        try await Task.sleep(for: .seconds(1.1))
        let stopped = try await call(AppletRequest(.recordStop, sessionID: session.id))
        XCTAssertEqual(stopped.mediaType, "video/mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.path), "Half a video is none")
    }

    private static func png(width: Int, height: Int) throws -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
    /// A black video, written as fast as it encodes.
    private static func video(seconds: Int, in root: URL) async throws -> Data {
        let url = root.appendingPathComponent("given.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        for frame in 0..<(seconds * 10) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: Int64(frame), timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
        await writer.finishWriting()
        return try Data(contentsOf: url)
    }
}
