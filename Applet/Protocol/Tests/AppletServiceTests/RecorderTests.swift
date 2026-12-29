// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import AppletService
import Foundation
import NoodletWeb
import XCTest

/// A host's encoder, standing in: it keeps what it is given.
@MainActor private final class StandInWriter: NoodletVideoWriter {
    var frames: [Int64] = []
    var sound: [Int16]?
    var cancelled = false

    func append(_ picture: NoodletPicture, at frame: Int64, patient: Bool) async throws -> Bool {
        frames.append(frame)
        return true
    }

    func finish(sound: [Int16]) async throws { self.sound = sound }
    func cancel() { cancelled = true }
}

/// How every host films a noodlet: frame by frame on the page's own clock when it can, as it runs when it cannot, with
/// the page's sound placed where it was heard.
@MainActor final class RecorderTests: XCTestCase {
    private let picture = NoodletPicture(width: 4, height: 4, stride: 16, pixels: Data(count: 64))

    /// On the page's clock every frame is filmed, in order, the clock moving one frame before each after the first.
    func testAFilmTakesEveryFrameOnThePagesClock() async throws {
        let writer = StandInWriter()
        var advanced = 0, ended = false
        let film = NoodletFilm(begin: { XCTAssertEqual($0, 30); return true }, advance: { advanced += 1 }, end: { ended = true })
        let recorder = NoodletRecorder(url: URL(fileURLWithPath: "/tmp/x.mp4"), film: film, writer: writer)
        recorder.start(picture: { self.picture }, duration: 0.2, take: nil)
        try await Task.sleep(for: .milliseconds(400))
        try await recorder.finish()
        XCTAssertEqual(writer.frames, [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(advanced, 5)
        XCTAssertTrue(ended)
    }

    /// A script is the whole recording: started once, with the first frame, and filmed until it ends, fails or runs out
    /// of time.
    func testAScriptSaysWhenTheRecordingEnds() async throws {
        for filmed in [true, false] {
            func record(ending: Int?, failing: Bool = false) async throws -> (StandInWriter, NoodletRecorder, [String]) {
                let writer = StandInWriter()
                var asked = 0, begun: [String] = []
                let take = PageTake(script: "jump()") { source in
                    if source.contains("jump()") { begun.append("after \(writer.frames.count)"); return "true" }
                    asked += 1
                    if failing { throw AppletError("Fell off.") }
                    return asked == ending ? "true" : "false"
                }
                let film = filmed ? NoodletFilm(begin: { _ in true }, advance: {}, end: {}) : nil
                let recorder = NoodletRecorder(url: URL(fileURLWithPath: "/tmp/x.mp4"), film: film, writer: writer)
                recorder.start(picture: { self.picture }, duration: 0.3, take: take)
                await recorder.played()
                return (writer, recorder, begun)
            }
            let (whole, ended, begun) = try await record(ending: 3)
            try await ended.finish()
            XCTAssertEqual(whole.frames.count, 3)
            XCTAssertEqual(begun, ["after 0"])
            XCTAssertFalse(ended.isCut)
            let (_, cut, _) = try await record(ending: nil)
            try await cut.finish()
            XCTAssertTrue(cut.isCut)
            let (left, failed, _) = try await record(ending: nil, failing: true)
            do { try await failed.finish(); XCTFail("Kept it") } catch { XCTAssertEqual(error.localizedDescription, "Fell off.") }
            XCTAssertTrue(left.cancelled)
        }
    }

    /// Whoever asked for a video hears that the page froze while it was filmed, and what that did to the video.
    func testARecordingSaysWhenThePageFroze() async throws {
        func record(filmed: Bool, freeze: Duration) async throws -> String? {
            let film = filmed ? NoodletFilm(begin: { _ in true }, advance: {}, end: {}) : nil
            let recorder = NoodletRecorder(url: URL(fileURLWithPath: "/tmp/x.mp4"), film: film, writer: StandInWriter())
            recorder.freeze = freeze
            recorder.start(picture: { self.picture }, duration: 0.1, take: nil)
            await recorder.played()
            try await recorder.finish()
            return recorder.freezes
        }
        // Every picture takes longer than no time at all, and none takes an hour.
        let filmed = try await record(filmed: true, freeze: .zero), live = try await record(filmed: false, freeze: .zero)
        XCTAssertTrue(filmed?.contains("froze") == true && filmed?.contains("sound") == true, filmed ?? "Nothing said")
        XCTAssertTrue(live?.contains("froze") == true && live?.contains("picture stands still") == true, live ?? "Nothing said")
        for filmed in [true, false] {
            let steady = try await record(filmed: filmed, freeze: .seconds(3600))
            XCTAssertNil(steady)
        }
    }

    /// Sound goes where it was heard, however late it arrives, with silence before it and nothing past the picture.
    func testSoundIsPlacedWhereItWasHeardAndCutToThePicture() async throws {
        let writer = StandInWriter()
        let recorder = NoodletRecorder(url: URL(fileURLWithPath: "/tmp/x.mp4"), film: nil, writer: writer)
        recorder.start(picture: { self.picture }, duration: 0.1, take: nil)
        try await Task.sleep(for: .milliseconds(250))
        recorder.appendAudio([7, 7, 8, 8], at: 0.5 / 48000 * 2)
        recorder.appendAudio(Array(repeating: 1, count: 48000 * 2 * 5), at: 0.05)
        try await recorder.finish()
        let sound = try XCTUnwrap(writer.sound)
        XCTAssertEqual(Array(sound.prefix(4)), [0, 0, 7, 7], "Placed one stereo sample in")
        // Three frames at 30 a second last a tenth of a second, which is as long as the sound may be.
        XCTAssertEqual(writer.frames.count, 3)
        XCTAssertEqual(sound.count, 48000 * 2 / 10)
    }

    /// Recorded at a few frames a second, the last one lasts as long as the one before, and so does the sound under it.
    func testTheLastFrameLastsAsLongAsTheOneBefore() {
        XCTAssertEqual(NoodletRecorder.end(of: 0, after: nil), 1)
        XCTAssertEqual(NoodletRecorder.end(of: 1, after: 0), 2, "Filmed, every slot has its frame")
        XCTAssertEqual(NoodletRecorder.end(of: 9, after: 6), 12)
        XCTAssertEqual(NoodletRecorder.end(of: 60, after: 30), 90)
    }

    /// A recording that captured nothing says so, and leaves no file.
    func testARecordingOfNothingFails() async {
        let writer = StandInWriter()
        let recorder = NoodletRecorder(url: URL(fileURLWithPath: "/tmp/x.mp4"), film: nil, writer: writer)
        recorder.start(picture: { throw AppletError("Not drawn.") }, duration: 1, take: nil)
        try? await Task.sleep(for: .milliseconds(100))
        do {
            try await recorder.finish()
            XCTFail("Nothing was captured")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Not drawn.")
        }
        XCTAssertTrue(writer.cancelled)
    }

    func testTheBitRateGrowsWithThePictureWithinBounds() {
        XCTAssertEqual(NoodletRecorder.bitRate(width: 320, height: 200), 2_000_000)
        XCTAssertEqual(NoodletRecorder.bitRate(width: 1280, height: 800), 12_000_000)
    }
}
