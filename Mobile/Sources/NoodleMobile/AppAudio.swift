// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFAudio

/// The phone's audio while Noodle has nothing of its own for the person to hear.
@MainActor enum AppAudio {
    /// Alongside other apps' music. iOS starts an app in a mode where anything it plays stops the music, even a
    /// background video without sound; only calls, recordings and voice messages should.
    static func rest() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
    }

    /// Gives the audio back once a call, a recording or a voice message ends, so music goes on and stays on. When it
    /// cannot be given back, something else is using it, such as the next call, and keeps its set-up.
    static func release() {
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) } catch { return }
        rest()
    }

    /// The same, unless a call, a recording or a noodlet has set the audio up for itself since.
    static func release(ifStill category: AVAudioSession.Category, mode: AVAudioSession.Mode) {
        let session = AVAudioSession.sharedInstance()
        guard session.category == category, session.mode == mode else { return }
        release()
    }
}
