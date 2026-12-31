// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleCore
import Testing
@testable import NoodleWindowsApp

/// Synthetic PCM only. Nothing here calls VoiceCaptureRun, starts a bot or connects a Hub.
@MainActor struct VoiceRecordingTests {
    static func sample() throws -> VoiceRecording {
        let capture = VoiceCapture()
        let samples = [Int16](repeating: -16384, count: 160)
        for _ in 0..<150 {
            _ = samples.withUnsafeBufferPointer { capture.append($0.baseAddress, count: $0.count) }
        }
        capture.stop()
        return try capture.finish(0)
    }

    @Test func waveDurationAndMeterComeFromCapturedSamples() throws {
        let sample = try Self.sample()
        #expect(sample.voice.duration == 1.5)
        #expect(sample.voice.transcript == nil)
        #expect(sample.voice.waveform == Array(repeating: 0.5, count: 75))
        #expect(VoicePlayback.duration(ofWave: sample.wave) == 1.5)
        #expect(sample.wave.count == 44 + 48_000)
        #expect(Array(sample.wave[44..<46]) == [0, 192])
    }

    @Test func cancellationBeforeOpeningAndFailuresDiscardPartialAudio() throws {
        let capture = VoiceCapture()
        capture.stop()
        #expect(!capture.append(nil, count: 100))
        #expect(!capture.meter.ready)
        for (status, reason): (UInt32, MicrophoneFailure) in [(0x80070005, .denied), (0x8889000A, .busy)] {
            let input = VoiceCapture()
            #expect(input.append(nil, count: 48_000))
            #expect(input.meter.silent)
            #expect(throws: reason) { try input.finish(Int32(bitPattern: status)) }
            #expect(!input.meter.ready)
            #expect(!input.append(nil, count: 100))
        }
    }

    @Test func disconnectOnlyPreservesAudioAlreadyCaptured() throws {
        for status: UInt32 in [0x80070490, 0x88890004] {
            let code = Int32(bitPattern: status)
            #expect(throws: MicrophoneFailure.missing) { try VoiceCapture().finish(code) }
            let input = VoiceCapture()
            #expect(input.append(nil, count: VoiceCapture.rate))
            let recording = try input.finish(code)
            #expect(recording.disconnected)
            #expect(recording.voice.duration == 1)
            #expect(recording.wave.count == 32_044)
            let cancelled = VoiceCapture()
            #expect(cancelled.append(nil, count: 100))
            cancelled.cancel()
            #expect(throws: CancellationError.self) { try cancelled.finish(code) }
        }
    }

    @Test func discardGuardSurvivesTheTransitionToPreview() throws {
        let input = VoiceCapture()
        #expect(input.append(nil, count: 3 * VoiceCapture.rate))
        #expect(!input.needsConfirmation)
        #expect(input.append(nil, count: 1))
        #expect(input.needsConfirmation)
        let preview = try input.finish(0)
        #expect(!preview.disconnected)
        #expect(input.needsConfirmation)
        #expect(preview.needsConfirmation)
    }

    @Test func cancellationAfterStopDiscardsThePreviewAndRejectsLatePackets() throws {
        let input = VoiceCapture()
        #expect(input.append(nil, count: 16_000))
        input.stop()
        input.cancel()
        #expect(input.meter.seconds == 0)
        #expect(!input.append(nil, count: 16_000))
        #expect(throws: CancellationError.self) { try input.finish(0) }
    }

    @Test func tenMinuteLimitStopsAndTrimsTheLastPacket() throws {
        let input = VoiceCapture()
        #expect(!input.append(nil, count: 601 * VoiceCapture.rate))
        #expect(input.meter.seconds == 600)
        #expect(try input.finish(0).voice.duration == 600)
    }

    @Test func offlineHubKeepsAudioForRetryThenRemovesIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let chats = HubChats(pairing: HubPairing(directory: folder, deviceName: "Test"), pause: { _ in })
        let thread = HubThread.bot(LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Ada", provider: "codex"),
                                           createdAt: Date()))
        let recording = try Self.sample()
        var upload: VoiceUpload? = try recording.upload()
        let url = try #require(upload?.url)
        try await chats.send(VoiceMessage.messageBody, recording: upload, to: thread)
        upload = nil
        let message = try #require(chats.messages(of: thread).last)
        #expect(message.conversationID == thread.conversationID)
        #expect(message.attachments.first?.voice == recording.voice)
        #expect(message.attachments.first?.mediaType == "audio/wav")
        #expect(chats.canTryAgain(message))
        try #expect(Data(contentsOf: url) == recording.wave)
        await chats.tryAgain(message)
        #expect(chats.messages(of: thread).count == 1)
        chats.deleteUnsent(message)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func failedLocalCommitRemovesImportedAudioAndTemporaryCopy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = WorkspaceRepository(rootURL: folder)
        try repository.prepare()
        let id = try repository.createAgent(named: "Ada").conversation.id
        var upload: VoiceUpload? = try Self.sample().upload()
        let url = try #require(upload?.url)
        var imported = false
        do {
            try LocalRuntime.withAttachments([], recording: upload, in: id, repository: repository) { attachments in
                imported = attachments.first?.voice != nil
                throw CancellationError()
            }
            Issue.record("Failed send returned success")
        } catch is CancellationError {}
        upload = nil
        #expect(imported)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try repository.loadAttachments(conversationID: id).isEmpty)
    }

    @Test func aFailedSendKeepsTheDraftAndRestoresFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = WorkspaceRepository(rootURL: folder)
        try repository.prepare()
        let conversation = try repository.createAgent(named: "Ada").conversation
        let id = conversation.id.uuidString
        let drafts = WindowDrafts()
        let missing = folder.appendingPathComponent("missing.pdf")
        drafts[id].draft.text = "Keep me"
        drafts[id].files = [missing]
        let source = StoreSource(folder: folder)
        do {
            try await drafts.sendVoice(Self.sample(), files: [missing], to: id, through: source)
            Issue.record("Should fail if the file is missing")
        } catch {}
        #expect(drafts[id].files == [missing])
        #expect(drafts[id].draft.text == "Keep me")
        #expect(try repository.loadAttachments(conversationID: conversation.id).isEmpty)
    }
}
