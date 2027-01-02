// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFAudio
@testable import NoodleMobile
import XCTest

/// Establishes the same category as an active call without opening a microphone.
/// These tests prove that other app audio changes the shared session; an actual
/// iPhone is still needed to establish the resulting routing and audible symptoms.
@MainActor final class CallAudioSessionTests: XCTestCase {
    func testOpeningANoodletPreservesTheCallRecordingCategory() async throws {
        try await withCallCategory { session in
            let sound = NoodletSound()
            sound.start()
            await AppAudio.drain()
            sound.stop()
            await AppAudio.drain()
            XCTAssertEqual(session.category, .playAndRecord, "A noodlet must not remove the active call's recording capability")
        }
    }

    func testClosingANoodletPreservesTheCallRecordingCategory() async throws {
        try await withCallCategory { session in
            NoodletSound().stop()
            await AppAudio.drain()
            XCTAssertEqual(session.category, .playAndRecord, "Closing a noodlet must not replace the call's audio session")
        }
    }

    func testEvenFailedVoiceMessagePlaybackPreservesTheCallRecordingCategory() async throws {
        try await withCallCategory { session in
            let playback = VoicePlayback()
            let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).missing-audio")
            await playback.toggle(url: missing)
            XCTAssertNotNil(playback.error, "The missing recording must fail without playing any audio")
            XCTAssertEqual(session.category, .playAndRecord, "Playback must not switch a call to an output-only category")
        }
    }

    /// iOS's own default stops other apps' music for anything the app plays, a silent background video too.
    func testMusicGoesOnWhileNothingIsHeard() async throws {
        try await withCallCategory { session in
            AppAudio.rest()
            await AppAudio.drain()
            XCTAssertEqual(session.category, .ambient)
        }
    }

    func testEndingACallGoesBackToPlayingAlongsideMusic() async throws {
        try await withCallCategory { session in
            let lease = AppAudio.acquire(.call)
            try await lease.run { try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default) }
            lease.release()
            await AppAudio.drain()
            XCTAssertEqual(session.category, .ambient)
        }
    }

    func testPlayingThroughACallDoesNotDeactivateIt() async throws {
        try await withCallCategory { session in
            let message = AppAudio.acquire(.voiceMessage)
            _ = try await message.startVoiceMessage { 0 }
            message.release()
            await AppAudio.drain()
            XCTAssertEqual(session.category, .playAndRecord)
        }
    }

    private func withCallCategory(_ body: @MainActor (AVAudioSession) async throws -> Void) async throws {
        await AppAudio.drain()
        let session = AVAudioSession.sharedInstance()
        let category = session.category, mode = session.mode, options = session.categoryOptions
        defer {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(category, mode: mode, options: options)
        }
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        XCTAssertEqual(session.category, .playAndRecord)
        try await body(session)
    }
}
