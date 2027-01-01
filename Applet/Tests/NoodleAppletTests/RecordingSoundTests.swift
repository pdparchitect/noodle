// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import XCTest

@testable import AppletService
@testable import NoodleApplet

/// A noodlet out of sight is silent on the Mac, but its recording is not.
@MainActor final class RecordingSoundTests: XCTestCase {
    func testABackgroundPageIsHeardInItsRecordingButNotOnTheMac() async throws {
        // Web Audio for one part of the page, a media element for the other.
        let page = """
            <title>Tone</title><audio id=a loop src=tone.wav></audio><script>
            const context = new AudioContext(), tone = context.createOscillator(), gain = context.createGain();
            gain.gain.value = 0.3;
            tone.connect(gain).connect(context.destination);
            tone.start();
            </script>
            """
        let (levels, muted) = try await record(page) { session in
            try await Task.sleep(for: .milliseconds(700))
            _ = try await session.web?.evaluate("await document.getElementById('a').play(); return true")
        }
        XCTAssertTrue(muted, "Recording made the page audible on the Mac.")
        // The oscillator alone, then the oscillator with the media element over it, which can take
        // a second to be heard on a busy machine.
        XCTAssertGreaterThan(levels(0.3, 0.6), 0.1, "The page's Web Audio is missing.")
        XCTAssertGreaterThan(levels(2.2, 2.7), levels(0.3, 0.6) + 0.05, "The media element is missing.")
    }

    /// Games start their music as they load, often from an element that is never in the page.
    func testMusicAlreadyPlayingWhenTheRecordingStartsIsHeard() async throws {
        let page = """
            <title>Tone</title><script>
            window.music = new Audio('tone.wav');
            music.loop = true;
            </script>
            """
        let (levels, _) = try await record(page) { _ in } before: { session in
            _ = try await session.web?.evaluate("await music.play(); return true")
        }
        XCTAssertGreaterThan(levels(0.5, 1.5), 0.2, "The music playing before the recording is missing.")
    }

    /// A page that freezes loses sound, which must not pull what it plays afterwards ahead of the picture.
    func testSoundStaysWithThePictureAfterThePageFroze() async throws {
        let page = """
            <title>Tone</title><script>
            const context = new AudioContext(), tone = context.createOscillator(), gain = context.createGain();
            gain.gain.value = 0;
            tone.connect(gain).connect(context.destination);
            tone.start();
            // A frozen page misses whole capture buffers while Web Audio keeps playing.
            // Drop four runs of four buffers (about 1.37 s) without timing a busy loop.
            const create = AudioContext.prototype.createScriptProcessor;
            window.dropped = new Promise(resolve => {
              AudioContext.prototype.createScriptProcessor = function (...args) {
                const processor = create.apply(this, args);
                AudioContext.prototype.createScriptProcessor = create;
                // Start from capture time. The film's timers can fall behind the soundtrack.
                const now = context.currentTime;
                gain.gain.setValueAtTime(0.5, now + 7);
                gain.gain.setValueAtTime(0, now + 8);
                let index = 0, missed = 0;
                processor.addEventListener('audioprocess', event => {
                  if (index < 32 && index % 8 >= 4) {
                    event.stopImmediatePropagation();
                    missed++;
                  }
                  if (++index === 32) resolve(missed);
                });
                return processor;
              };
            });
            </script>
            """
        let (levels, _) = try await record(page, seconds: 9) { session in
            let dropped = try await session.web?.evaluate("return await window.dropped")
            XCTAssertEqual(dropped, "16", "The page did not lose the expected capture buffers.")
        } before: { session in
            _ = try await session.web?.evaluate("await context.resume(); return true")
        }
        XCTAssertLessThan(levels(6.2, 6.8), 0.01, "The sound is ahead of the picture.")
        XCTAssertGreaterThan(levels(7.45, 7.85), 0.1, "The sound is not where the page played it.")
    }

    /// A noodlet that draws slowly is filmed slower than real time, while its sound keeps real time. The sound stays
    /// whole: following the film's clock, it would jump back every few seconds.
    func testTheSoundOfASlowlyDrawnPageIsNotCutUp() async throws {
        let page = """
            <title>Tone</title><script>
            const context = new AudioContext(), tone = context.createOscillator(), gain = context.createGain();
            gain.gain.value = 0;
            tone.connect(gain).connect(context.destination);
            tone.start();
            let x = 1, turns = 0;
            const work = count => { for (let i = 0; i < count; i++) x = Math.sin(x + i); };
            window.measure = () => { for (const start = performance.now(); performance.now() - start < 45;) { work(2000); turns += 2000; } };
            const draw = () => { work(turns); requestAnimationFrame(draw); };
            // A tone every half second, timed by the sound itself.
            window.go = () => {
              for (let beat = 0; beat < 16; beat++) {
                gain.gain.setValueAtTime(0.5, context.currentTime + 0.3 + beat / 2);
                gain.gain.setValueAtTime(0, context.currentTime + 0.5 + beat / 2);
              }
              draw();
            };
            </script>
            """
        let (levels, _) = try await record(page, seconds: 6) { session in
            _ = try await session.web?.evaluate("go(); return true")
        } before: { session in
            _ = try await session.web?.evaluate("await context.resume(); measure(); return true")
        }
        // Where each tone starts, to a hundredth of a second.
        var starts: [Double] = [], loud = false
        for step in 0..<540 {
            let at = Double(step) / 100, now = levels(at, at + 0.02) > 0.1
            if now, !loud { starts.append(at) }
            loud = now
        }
        XCTAssertGreaterThanOrEqual(starts.count, 8, "Sound is missing: \(starts)")
        for (one, next) in zip(starts, starts.dropFirst()) {
            XCTAssertEqual(next - one, 0.5, accuracy: 0.08, "The sound jumps after \(one) s: \(starts)")
        }
    }

    /// Opens `page` in the background, records it for `seconds` while `during` runs, and
    /// returns the recording's sound levels and whether the page stayed muted on the Mac.
    private func record(
        _ page: String, seconds: Double = 3, during: (NoodletSession) async throws -> Void,
        before: (NoodletSession) async throws -> Void = { _ in }
    ) async throws -> (levels: (Double, Double) -> Double, muted: Bool) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "RecordingSound." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        let runtime = AppletRuntime(library: library, defaults: defaults)
        var validate = AppletRequest(.validate)
        validate.path = try botNoodlet([
            "noodlet.json": try JSONEncoder().encode(NoodletManifest(title: "Tone")),
            "index.html": Data(page.utf8),
            "tone.wav": Self.wave(seconds: 2),
        ], named: "Tone", owner: "author", root: root)
        validate.owner = "author"
        let installed = try await runtime.handle(validate, identity: AppletBuildIdentity.current.noodleID).checked()
        let package = try library.package(for: try XCTUnwrap(installed.noodletID))
        var open = AppletRequest(.open)
        open.path = package.url.path
        open.owner = "author"
        open.mode = "background"
        let started = try await runtime.handle(open, identity: AppletBuildIdentity.current.noodleID).checked()
        let sessionID = try XCTUnwrap(started.sessionID)
        let session = try XCTUnwrap(runtime.sessions[sessionID])
        defer { session.stop() }
        try await before(session)

        var record = AppletRequest(.recordStart)
        record.sessionID = sessionID
        // Ask for exactly the seconds recorded. A film stopped once its time is up finishes
        // the frames a busy machine still owes it; one stopped early is cut where filming has
        // reached, and its sound with it, which can leave less.
        record.duration = seconds
        _ = try await runtime.handle(record, identity: AppletBuildIdentity.current.noodleID).checked()
        let clock = ContinuousClock(), start = clock.now
        try await during(session)
        try await Task.sleep(until: start + .seconds(seconds))
        var stop = AppletRequest(.recordStop)
        stop.sessionID = sessionID
        _ = try await runtime.handle(stop, identity: AppletBuildIdentity.current.noodleID).checked()

        let captures = root.appendingPathComponent("Captures")
        let video = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: captures, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "mp4" })
        return (try await RecordingTests.levels(video), try XCTUnwrap(session.web).muted)
    }

    /// A mono 16-bit sine, loud enough to tell apart from the oscillator.
    static func wave(seconds: Int) -> Data {
        let rate = 48000, count = rate * seconds
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(UInt32(36 + count * 2))
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(UInt32(rate)); append(UInt32(rate * 2))
        append(UInt16(2)); append(UInt16(16))
        data.append(Data("data".utf8))
        append(UInt32(count * 2))
        for frame in 0..<count { append(Int16(sin(Double(frame) * 2 * .pi * 660 / Double(rate)) * 20000)) }
        return data
    }
}
