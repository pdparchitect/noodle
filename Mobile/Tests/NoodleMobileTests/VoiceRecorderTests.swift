// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFoundation
@testable import NoodleMobile
import Speech
import Testing
import Synchronization
import UIKit

@MainActor @Suite struct VoiceRecorderTests {
    @Test func discardingAnIdleRecorderDoesNotDeactivateAnotherCallsAudio() async {
        let audio = AppAudio.Coordinator(isRecording: { false }, deactivate: { Issue.record("An idle recorder released audio") })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let recorder = VoiceRecorder(directory: directory, audio: audio)
        await recorder.discard()
        await audio.drain()
    }

    private final class SlowInput: VoiceInput {
        let entered = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let events = Mutex<[String]>([])

        let blockEngine: Bool

        init(blockEngine: Bool) { self.blockEngine = blockEngine }

        private func waitForCancellation() {
            entered.continuation.yield(())
            // Let an incorrect main-thread implementation fail without hanging the suite.
            if Thread.isMainThread { Issue.record("Starting audio blocked the main thread"); return }
            resume.wait()
        }
        func activate() {
            events.withLock { $0.append("activate") }
            if !blockEngine { waitForCancellation() }
        }
        func start() {
            events.withLock { $0.append("start") }
            if blockEngine { waitForCancellation() }
        }
        func stop() { events.withLock { $0.append("stop") } }
    }

    @Test(arguments: [false, true])
    func cancellationDuringActivationOrEngineStartGivesBackAudio(blockEngine: Bool) async {
        let input = SlowInput(blockEngine: blockEngine)
        let audio = AppAudio.Coordinator(isRecording: { false }, deactivate: { input.events.withLock { $0.append("release") } })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let recorder = VoiceRecorder(directory: directory, audio: audio)
        recorder.start { _ in input }
        #expect(recorder.phase == .preparing)
        var progress = input.entered.stream.makeAsyncIterator()
        _ = await progress.next()
        #expect(recorder.phase == .preparing)
        await recorder.discard()
        input.resume.signal()
        await audio.drain()
        #expect(recorder.phase == .idle)
        #expect(!recorder.hasAudio)
        let expected = blockEngine ? ["activate", "start", "stop", "release"] : ["activate", "stop", "release"]
        #expect(input.events.withLock { $0 } == expected)
    }

    @Test func playbackAndRecordingHandOffInOrderEvenWhenAReleaseIsLate() async throws {
        let events = Mutex<[String]>([])
        let audio = AppAudio.Coordinator(isRecording: { false }, deactivate: { events.withLock { $0.append("release") } })
        let first = audio.acquire(.playback)
        try await first.run { events.withLock { $0.append("play") } }
        let recording = audio.acquire(.recording)
        try await recording.run { events.withLock { $0.append("record") } }
        first.release { events.withLock { $0.append("stop player") } }
        recording.release()
        let second = audio.acquire(.playback)
        try await second.run { events.withLock { $0.append("play again") } }
        #expect(events.withLock { $0 } == ["play", "record", "stop player", "release", "play again"])
        let third = audio.acquire(.playback)
        try await third.run { events.withLock { $0.append("new player") } }
        second.release()
        try await third.run { events.withLock { $0.append("still playing") } }
        third.release()
        await audio.drain()
        #expect(events.withLock { Array($0.suffix(3)) } == ["new player", "still playing", "release"])
    }

    @Test func playbackCannotReleaseAMicrophoneSessionEstablishedByTheSystem() async {
        let systemCall = Mutex(false)
        let audio = AppAudio.Coordinator(isRecording: { systemCall.withLock { $0 } }, deactivate: {
            Issue.record("Playback released the call’s microphone session")
        })
        let playback = audio.acquire(.voiceMessage)
        await audio.drain()
        systemCall.withLock { $0 = true }
        playback.release()
        await audio.drain()
    }

    // Dictating keeps the screen awake, and ending it leaves a noodlet's own hold in place.
    @Test func dictationKeepsTheScreenAwakeWithoutClobberingOtherHolds() {
        #expect([VoiceRecorder.Phase.preparing, .recording, .finishing].allSatisfy(VoiceRecorder.keepsAwake))
        #expect(![VoiceRecorder.Phase.idle, .ready, .failed].contains(where: VoiceRecorder.keepsAwake))
        defer { KeepAwake.dictating = false; KeepAwake.set(false) }
        KeepAwake.set(false)
        KeepAwake.dictating = true
        #expect(UIApplication.shared.isIdleTimerDisabled)
        KeepAwake.set(false)
        #expect(UIApplication.shared.isIdleTimerDisabled, "Another holder letting go must not end dictation's hold")
        KeepAwake.set(true)
        KeepAwake.dictating = false
        #expect(UIApplication.shared.isIdleTimerDisabled, "Dictation ending must not end a noodlet's hold")
        KeepAwake.set(false)
        #expect(!UIApplication.shared.isIdleTimerDisabled)
    }

    // The engine delivers tapped audio on its own thread, never on the main actor.
    @Test func theMicrophoneTapRunsOffTheMainActor() async throws {
        let source = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let target = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let stream = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(64))
        let sink = try VoiceAudioSink(url: url, targetFormat: target, continuation: stream.continuation)

        // Offline before the mixer is first touched, so the engine never wires up the simulator's audio device.
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: source, maximumFrameCount: 4096)
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: source)
        VoiceRecorder.tap(engine.mainMixerNode, into: sink)
        let sound = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 16_000))
        sound.frameLength = 16_000
        player.scheduleBuffer(sound, completionHandler: nil)
        try engine.start()
        player.play()
        let output = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4096))
        for _ in 0..<4 { _ = try engine.renderOffline(4096, to: output) }
        for _ in 0..<50 where sink.snapshot().duration == 0 { try await Task.sleep(for: .milliseconds(20)) }
        engine.stop()
        sink.finish()
        #expect(sink.snapshot().duration > 0)
    }

    // Audio arrives in uneven chunks; the meter still moves the same distance every frame.
    @Test func theLiveMeterScrollsAtAnEvenPaceBetweenChunks() {
        let frame = 1.0 / 60
        var positions: [Double] = []
        for step in 60..<120 {
            let elapsed = Double(step) * frame
            // Whole 4096-frame buffers at 48 kHz, read every 100 ms: the samples the view has lag and jump.
            let polled = (elapsed / 0.1).rounded(.down) * 0.1
            let delivered = (polled * 48_000 / 4096).rounded(.down) * 4096 / 48_000
            positions.append(LiveVoiceWaveform.position(elapsed: elapsed, sampleCount: Int(delivered / 0.05)))
        }
        let steps = zip(positions.dropFirst(), positions).map { $0 - $1 }
        #expect(steps.allSatisfy { abs($0 - frame / 0.05) < 0.000001 })
    }

    @Test func theLiveMeterNeverRunsAheadOfTheAudio() {
        #expect(LiveVoiceWaveform.position(elapsed: 5, sampleCount: 20) == 20)
    }
}
