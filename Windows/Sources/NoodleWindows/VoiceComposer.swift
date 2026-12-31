// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WinSDK
import WinUI

/// One explicit Start per capture. No microphone is opened by showing the dialog, retrying or returning from Settings.
@MainActor final class VoiceComposer {
    private let dialog: ContentDialog
    private let detail: TextBlock
    private let clock: TextBlock
    private let meter: ProgressBar
    private let action: Button
    private let play: Button
    private let send: (VoiceRecording) async throws -> Void
    private var capture: VoiceCapture?
    private var preview: VoiceRecording?
    private var failed: MicrophoneFailure?
    private let player = Foundation.UUID()
    private var dismissed = false
    private var confirming = false
    private var sending = false

    init(over root: Grid, title: String, fileCount: Int, send: @escaping (VoiceRecording) async throws -> Void) {
        self.send = send
        let files = fileCount == 1 ? "Send will include your attached file." : "Send will include your \(fileCount) attached files."
        dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Voice message" CloseButtonText="Cancel">
          <StackPanel Spacing="14">
            <TextBlock Text="To \(MessageText.escaped(title))" Style="{StaticResource BodyStrongTextBlockStyle}" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="\(files)" TextWrapping="Wrap" Visibility="\(fileCount == 0 ? "Collapsed" : "Visible")"/>
            <TextBlock x:Name="Detail" TextWrapping="Wrap"/>
            <TextBlock x:Name="Clock" Style="{StaticResource TitleTextBlockStyle}" Visibility="Collapsed"/>
            <ProgressBar x:Name="Level" Maximum="1" Visibility="Collapsed" AutomationProperties.Name="Microphone level"/>
            <StackPanel Orientation="Horizontal" Spacing="8">
              <Button x:Name="Play" Content="Play" Visibility="Collapsed"/>
              <Button x:Name="Action" Style="{StaticResource AccentButtonStyle}"/>
            </StackPanel>
          </StackPanel>
        </ContentDialog>
        """, over: root)
        detail = Xaml.find(dialog, "Detail")
        clock = Xaml.find(dialog, "Clock")
        meter = Xaml.find(dialog, "Level")
        action = Xaml.find(dialog, "Action")
        play = Xaml.find(dialog, "Play")
        action.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.advance() } }
        play.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.listen() } }
        dialog.closing.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, !self.dismissed, !self.sending else { return }
                if self.confirming {
                    args?.cancel = true
                    self.keep()
                } else if self.capture?.needsConfirmation == true || self.preview?.needsConfirmation == true {
                    args?.cancel = true
                    self.confirming = true
                    self.stopPlaying()
                    if let capture = self.capture {
                        self.action.isEnabled = false
                        capture.stop()
                    } else {
                        self.showPreview()
                    }
                }
            }
        }
        prepare()
    }

    private func keep() {
        confirming = false
        if preview != nil { showPreview() }
    }

    private func showPreview() {
        guard let preview else { return }
        dialog.closeButtonText = confirming ? "" : "Cancel"
        play.visibility = .visible
        if confirming {
            detail.text = "Delete this recording?"
            play.content = "Delete"
            action.content = "Keep"
            _ = try? action.focus(.keyboard)
        } else {
            detail.text = preview.disconnected
                ? "The microphone disconnected. You can listen to what was recorded and send it, or cancel to delete it."
                : "Listen before sending or cancel to delete this recording."
            play.content = "Play"
            action.content = "Send"
            _ = try? play.focus(.keyboard)
        }
    }

    private func prepare() {
        failed = nil
        action.content = "Start recording"
        detail.text = "Your recording stays on this PC until you choose Send. You can listen to it first. Cancel deletes it."
    }

    func show() async {
        _ = await Dialog.show(dialog, while: { !dismissed })
        cancel()
    }

    func cancel() {
        guard !dismissed else { return }
        dismissed = true
        capture?.cancel()
        stopPlaying()
        preview = nil
        try? dialog.hide()
    }

    private func stopPlaying() {
        if VoicePlayback.isPlaying(player) { VoicePlayback.stop() }
    }

    private func listen() {
        if confirming { return cancel() }
        guard let preview else { return }
        if VoicePlayback.isPlaying(player) { return stopPlaying() }
        if VoicePlayback.play(player, wave: preview.wave, seconds: preview.voice.duration, stopped: { [weak self] in
            self?.play.content = "Play"
        }) { play.content = "Stop playback" }
        else { detail.text = "Windows couldn’t play the recording." }
    }

    private func advance() {
        guard !dismissed else { return }
        if confirming { return keep() }
        if let capture {
            action.isEnabled = false
            detail.text = "Finishing recording…"
            capture.stop()
        } else if let failed {
            if failed == .denied {
                _ = ShellExecuteW(nil, "open".wide, "ms-settings:privacy-microphone".wide, nil, nil, SW_SHOWNORMAL)
            }
            prepare()
        } else if let preview {
            stopPlaying()
            action.isEnabled = false
            play.isEnabled = false
            sending = true
            dialog.closeButtonText = "Close"
            detail.text = "Sending…"
            Task {
                do {
                    try await send(preview)
                    cancel()
                } catch {
                    guard !dismissed else { return }
                    sending = false
                    dialog.closeButtonText = "Cancel"
                    detail.text = error.localizedDescription
                    action.isEnabled = true
                    play.isEnabled = true
                }
            }
        } else {
            VoicePlayback.stop()
            let input = VoiceCapture()
            capture = input
            action.content = "Stop"
            action.isEnabled = false
            clock.visibility = .visible
            clock.text = "0:00"
            meter.visibility = .visible
            detail.text = "Opening microphone…"
            Task { await record(input) }
        }
    }

    private static func time(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func record(_ input: VoiceCapture) async {
        let update = Task {
            while !Task.isCancelled, !dismissed {
                let reading = input.meter
                if reading.ready {
                    action.isEnabled = true
                    clock.text = Self.time(reading.seconds)
                    meter.value = Double(reading.peak)
                    detail.text = reading.silent ? "Recording, but no sound detected. Check your microphone." : "Recording…"
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
        let result = await Task.detached(priority: .userInitiated) { try input.run() }.result
        update.cancel()
        capture = nil
        guard !dismissed else { return }
        action.isEnabled = true
        meter.visibility = .collapsed
        switch result {
        case .success(let recording):
            preview = recording
            clock.text = Self.time(max(1, Int(recording.voice.duration.rounded())))
            showPreview()
        case .failure(let error):
            confirming = false
            let failure = error as? MicrophoneFailure ?? .unavailable
            failed = failure
            detail.text = failure.message
            clock.visibility = .collapsed
            action.content = failure == .denied ? "Open microphone settings" : "Retry"
        }
    }
}
