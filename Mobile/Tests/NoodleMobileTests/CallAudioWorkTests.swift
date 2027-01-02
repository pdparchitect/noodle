// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Synchronization
import Testing
@testable import NoodleMobile

@MainActor struct CallAudioWorkTests {
    @Test func replacedNoodletCannotReleaseTheNewNoodletsSound() async {
        let events = Mutex([String]())
        let audio = AppAudio.Coordinator(isRecording: { false }, deactivate: {
            events.withLock { $0.append("release") }
        })
        let first = NoodletSound(audio: audio) {
            #expect(!Thread.isMainThread)
            events.withLock { $0.append("first") }
        }
        let second = NoodletSound(audio: audio) {
            #expect(!Thread.isMainThread)
            events.withLock { $0.append("second") }
        }
        first.start()
        await audio.drain()
        second.start()
        first.stop()
        await audio.drain()
        #expect(events.withLock { $0 } == ["first", "second"])
        second.stop()
        await audio.drain()
        #expect(events.withLock { $0 } == ["first", "second", "release"])
    }

    @Test func stoppedPictureCannotStartWhenItsAudioCallbackArrives() async {
        let audio = AppAudio.Coordinator(isRecording: { false }, deactivate: {})
        let sound = NoodletSound(audio: audio, activate: {})
        var starts = [String]()
        let stale = sound.start { starts.append("first") }
        sound.stop()
        let current = sound.start { starts.append("second") }
        await stale?.value
        await current?.value
        #expect(starts == ["second"])
        sound.stop()
        await audio.drain()
    }

    @Test func aCallTakingOverPreventsPendingPictureStartup() async {
        let audio = AppAudio.Coordinator(isRecording: { false }, deactivate: {})
        let sound = NoodletSound(audio: audio, activate: {})
        var started = false
        let pending = sound.start { started = true }
        let call = audio.acquire(.call)
        await pending?.value
        #expect(!started)
        sound.stop()
        call.release()
        await audio.drain()
    }

    @Test func callConfigurationRunsOffMainAndEndingDuringStartupDropsTheResult() async throws {
        let events = Mutex([String]())
        let audio = AppAudio.Coordinator(isRecording: { false }, deactivate: { events.withLock { $0.append("release") } })
        let began = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let setup = CallSessionSetup(audio: audio) {
            #expect(!Thread.isMainThread)
            began.continuation.yield()
            if !Thread.isMainThread { resume.wait() }
            events.withLock { $0.append("configured") }
        }
        let id = UUID()
        let pending = Task { try await setup.prepare(id) }
        for await _ in began.stream { break }
        setup.end(id)
        resume.signal()
        do {
            try await pending.value
            Issue.record("A cancelled call must not be fulfilled")
        } catch is CancellationError {}
        await audio.drain()
        #expect(events.withLock { $0 } == ["configured", "release"])
    }
}
