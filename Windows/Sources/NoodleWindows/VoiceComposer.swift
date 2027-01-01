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
    private let play: Button
    private let speech: StackPanel
    private let caption: TextBlock
    private let download: Button
    private let decline: Button
    private var processing: Task<Void, Never>?
    private var speechFailed = false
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
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Voice message" CloseButtonText="Cancel" DefaultButton="Primary">
          <StackPanel Spacing="14" Width="496">
            <TextBlock Text="To \(MessageText.escaped(title))" Style="{StaticResource BodyStrongTextBlockStyle}" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="\(files)" TextWrapping="Wrap" Visibility="\(fileCount == 0 ? "Collapsed" : "Visible")"/>
            <TextBlock x:Name="Detail" TextWrapping="Wrap"/>
            <StackPanel Orientation="Horizontal" Spacing="14">
              <TextBlock x:Name="Clock" Style="{StaticResource TitleTextBlockStyle}" Visibility="Collapsed"/>
              <Button x:Name="Play" Content="Play" Visibility="Collapsed" VerticalAlignment="Center"/>
            </StackPanel>
            <ProgressBar x:Name="Level" Maximum="1" Visibility="Collapsed" AutomationProperties.Name="Microphone level"/>
            <StackPanel x:Name="Speech" Spacing="8" Visibility="Collapsed">
              <ScrollViewer MaxHeight="160" HorizontalScrollBarVisibility="Disabled">
                <TextBlock x:Name="Caption" TextWrapping="Wrap" IsTextSelectionEnabled="True"/>
              </ScrollViewer>
              <StackPanel Orientation="Horizontal" Spacing="8">
                <Button x:Name="Download" Content="Download"/>
                <Button x:Name="Decline" Content="Audio Only"/>
              </StackPanel>
            </StackPanel>
          </StackPanel>
        </ContentDialog>
        """, over: root)
        detail = Xaml.find(dialog, "Detail")
        clock = Xaml.find(dialog, "Clock")
        meter = Xaml.find(dialog, "Level")
        play = Xaml.find(dialog, "Play")
        speech = Xaml.find(dialog, "Speech")
        caption = Xaml.find(dialog, "Caption")
        download = Xaml.find(dialog, "Download")
        decline = Xaml.find(dialog, "Decline")
        download.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.choose(true) } }
        decline.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.choose(false) } }
        play.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.listen() } }
        dialog.closing.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, !self.dismissed, !self.sending else { return }
                if args?.result == .primary {
                    args?.cancel = true
                    self.advance()
                } else if self.confirming {
                    if args?.result == .secondary { return }
                    args?.cancel = true
                    self.keep()
                } else if self.capture?.needsConfirmation == true || self.preview?.needsConfirmation == true {
                    args?.cancel = true
                    self.confirming = true
                    self.stopPlaying()
                    if let capture = self.capture {
                        self.dialog.isPrimaryButtonEnabled = false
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
        dialog.secondaryButtonText = confirming ? "Delete" : ""
        play.visibility = confirming ? .collapsed : .visible
        speech.visibility = .collapsed
        if confirming {
            detail.text = "Delete this recording?"
            dialog.primaryButtonText = "Keep"
            _ = try? dialog.focus(.keyboard)
        } else {
            detail.text = preview.disconnected
                ? "The microphone disconnected. You can listen to what was recorded and send it, or cancel to delete it."
                : "Listen before sending or cancel to delete this recording."
            play.content = "Play"
            dialog.primaryButtonText = "Send"
            showSpeech(preview)
            _ = try? play.focus(.keyboard)
        }
    }

    private func choose(_ enabled: Bool) {
        do { try VoiceText.setEnabled(enabled) }
        catch { detail.text = error.localizedDescription; return }
        speechFailed = false
        showPreview()
    }

    private func showSpeech(_ recording: VoiceRecording) {
        let allowed = VoiceText.choice
        guard allowed != false else { return }
        speech.visibility = .visible
        download.visibility = .collapsed
        decline.visibility = .collapsed
        if let text = recording.voice.transcript {
            caption.text = text
        } else if allowed == nil {
            caption.text = "Send your words as text too? Noodle needs a speech model for that, a one-time download of 148 MB from Hugging Face. Your recordings are turned into text on this PC."
            download.visibility = .visible
            decline.visibility = .visible
            dialog.primaryButtonText = "Send"
        } else if speechFailed {
            caption.text = "Couldn’t transcribe this recording. You can still send the audio."
            download.content = "Retry"
            download.visibility = .visible
            dialog.primaryButtonText = "Send Audio Only"
        } else {
            dialog.primaryButtonText = "Send Audio Only"
            guard processing == nil else { return }
            let file = VoiceText.file
            caption.text = FileManager.default.fileExists(atPath: file.path) ? "Preparing transcription…" : "Downloading speech model…"
            processing = Task { [weak self] in
                let result: VoiceRecording?
                do {
                    let model = try await VoiceText.model(at: file, allowed: true, progress: { [weak self] count in
                        await self?.progress(count)
                    })
                    try Task.checkCancellation()
                    self?.caption.text = "Transcribing on this PC…"
                    let slow = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(recording.voice.duration)) } catch { return }
                        guard let self, !dismissed, processing != nil else { return }
                        caption.text = "Transcription is taking longer than the recording. You can send just the audio now."
                    }
                    defer { slow.cancel() }
                    result = await VoiceText.recognize(recording, model: model)
                } catch { result = nil }
                guard let self, !Task.isCancelled, !dismissed else { return }
                processing = nil
                speechFailed = result == nil
                preview = result ?? recording
                if !confirming {
                    dialog.primaryButtonText = "Send"
                    showSpeech(result ?? recording)
                }
            }
        }
    }

    private func progress(_ bytes: Int) {
        guard !Task.isCancelled, !dismissed else { return }
        caption.text = bytes == VoiceText.size ? "Checking speech model…" : "Downloading speech model… \(bytes / 1_000_000) of 148 MB"
    }

    private func prepare() {
        failed = nil
        dialog.primaryButtonText = "Start Recording"
        detail.text = "Your recording stays on this PC until you choose Send. You can listen to it first. Cancel deletes it."
    }

    func show() async {
        _ = await Dialog.show(dialog, while: { !dismissed })
        cancel()
    }

    func cancel() {
        guard !dismissed else { return }
        dismissed = true
        processing?.cancel()
        capture?.cancel()
        stopPlaying()
        preview = nil
        try? dialog.hide()
    }

    private func stopPlaying() {
        if VoicePlayback.isPlaying(player) { VoicePlayback.stop() }
    }

    private func listen() {
        guard !confirming else { return }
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
            dialog.isPrimaryButtonEnabled = false
            detail.text = "Finishing recording…"
            capture.stop()
        } else if let failed {
            if failed == .denied {
                _ = ShellExecuteW(nil, "open".wide, "ms-settings:privacy-microphone".wide, nil, nil, SW_SHOWNORMAL)
            }
            prepare()
        } else if let preview {
            processing?.cancel()
            processing = nil
            speech.visibility = .collapsed
            stopPlaying()
            dialog.isPrimaryButtonEnabled = false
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
                    showPreview()
                    dialog.closeButtonText = "Cancel"
                    detail.text = error.localizedDescription
                    dialog.isPrimaryButtonEnabled = true
                    play.isEnabled = true
                }
            }
        } else {
            VoicePlayback.stop()
            let input = VoiceCapture()
            capture = input
            dialog.primaryButtonText = "Stop"
            dialog.isPrimaryButtonEnabled = false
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

    // Disabling Start while the microphone opens moves keyboard focus to Cancel.
    // Return it to Stop once, leaving subsequent keyboard navigation alone.
    private func focusStop(in element: DependencyObject) -> Bool {
        if let button = element as? Button, button.name == "PrimaryButton" {
            return (try? button.focus(.keyboard)) == true
        }
        let count = (try? VisualTreeHelper.getChildrenCount(element)) ?? 0
        for index in 0..<max(0, count) {
            if let child = try? VisualTreeHelper.getChild(element, index), focusStop(in: child) { return true }
        }
        return false
    }

    private func record(_ input: VoiceCapture) async {
        let update = Task {
            var started = false
            while !Task.isCancelled, !dismissed {
                let reading = input.meter
                if reading.ready {
                    if !started {
                        started = true
                        dialog.isPrimaryButtonEnabled = true
                        if !focusStop(in: dialog) { _ = try? dialog.focus(.keyboard) }
                    }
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
        dialog.isPrimaryButtonEnabled = true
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
            dialog.primaryButtonText = failure == .denied ? "Open microphone settings" : "Retry"
        }
    }
}
