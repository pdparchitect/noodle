// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if NOODLE_KEYBOARD_TRIAL
import AVFoundation
import Speech
import SwiftUI

struct DictationSetup: View {
    @State private var status = ""
    @State private var asking = false
    @State private var sample = ""

    var body: some View {
        Form {
            Section {
                Text("Add Noodle Dictation in iPhone Settings → General → Keyboard → Keyboards. Allow Full Access to try Speak. You can still use the text preview without it.")
                Button("Check Microphone and Speech Access") {
                    asking = true
                    Task {
                        defer { asking = false }
                        guard await AVAudioApplication.requestRecordPermission() else {
                            status = "Allow Noodle in Settings → Privacy & Security → Microphone."
                            return
                        }
                        let permission = await withCheckedContinuation { continuation in
                            SFSpeechRecognizer.requestAuthorization { @Sendable value in continuation.resume(returning: value) }
                        }
                        guard permission == .authorized else {
                            status = "Allow Noodle in Settings → Privacy & Security → Speech Recognition."
                            return
                        }
                        status = SFSpeechRecognizer()?.supportsOnDeviceRecognition == true
                            ? "Ready to try Speak."
                            : "On-device recognition is unavailable in your current language. Try the system microphone."
                    }
                }.disabled(asking)
                if !status.isEmpty { Text(status) }
            } footer: {
                Text("This checks permissions only. Speak listens for up to 20 seconds and transcribes on this device. The trial sends nothing to a bot.")
            }
            Section("Try the keyboard") {
                TextField("Tap here, then switch keyboards", text: $sample, axis: .vertical)
                Text("Try Speak, then Stop and Insert. Next, try the system microphone if it appears. Tap Use This Text to check what the panel can see.")
            }
            Section("Return to the normal app") {
                Text("In TestFlight, open Noodle → Previous Builds and install your previous normal build. Don’t delete Noodle. Your chats and paired Hubs should stay in place.")
            }
        }
        .navigationTitle("Dictation Trial")
    }
}
#endif
