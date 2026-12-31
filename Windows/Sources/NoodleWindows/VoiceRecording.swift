// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CVoiceCapture
import Foundation
import HubClient
import HubLink
import NoodleCore

/// Only Send creates a file. The preview plays the same WAV bytes the Hub or local workspace will receive.
struct VoiceRecording: Sendable {
    let wave: Data
    let voice: LinkVoice
    let disconnected: Bool
    var needsConfirmation: Bool { voice.duration > Self.discardThreshold }
    static let discardThreshold: TimeInterval = 3

    func upload() throws -> VoiceUpload { try VoiceUpload(wave: wave, voice: voice) }
}

enum MicrophoneFailure: Error, Equatable {
    case denied, missing, busy, unavailable

    init(status: Int32) {
        switch UInt32(bitPattern: status) {
        case 0x80070005, 0x800704EC: self = .denied // Access denied, disabled by policy.
        case 0x80070490, 0x88890004: self = .missing // No endpoint, device removed.
        case 0x8889000A: self = .busy // Another app has exclusive use.
        default: self = .unavailable
        }
    }

    var message: String {
        switch self {
        case .denied: "Microphone access is off. In Windows Settings, allow microphone access for desktop apps, then return here and choose Start recording."
        case .missing: "No microphone is available. Connect one and check the default input in Windows sound settings."
        case .busy: "Another app is using the microphone. Close that app and try again."
        case .unavailable: "The microphone couldn’t record audio. Check your input device in Windows sound settings."
        }
    }
}

/// One worker opens and releases WASAPI. The UI can only stop it or read its meter.
final class VoiceCapture: @unchecked Sendable {
    static let rate = 16_000
    private let lock = NSLock()
    private var stopped = false
    // Keep this flag through finish, until the UI receives the preview.
    private var confirmDiscard = false

    var needsConfirmation: Bool { lock.withLock { confirmDiscard } }

    private var cancelled = false
    private var pcm = Data()
    private var peaks = [Float]()
    private var lastSound = 0

    var meter: (seconds: Int, peak: Float, silent: Bool, ready: Bool) {
        lock.withLock {
            (pcm.count / (2 * Self.rate), peaks.suffix(10).max() ?? 0,
             pcm.count - lastSound >= 6 * Self.rate, !stopped && !pcm.isEmpty)
        }
    }

    func stop() { lock.withLock { stopped = true } }

    func cancel() {
        lock.withLock {
            cancelled = true
            stopped = true
            pcm = Data()
            peaks = []
        }
    }

    func append(_ samples: UnsafePointer<Int16>?, count: Int) -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            let limit = 600 * Self.rate * 2
            let frames = min(count, (limit - pcm.count) / 2)
            guard frames > 0 else { return pcm.count < limit }
            var peak: Float = 0
            if let samples {
                let input = UnsafeBufferPointer(start: samples, count: frames)
                for sample in input { peak = max(peak, abs(Float(sample)) / 32768) }
                pcm.append(UnsafeBufferPointer(start: samples, count: frames))
            } else {
                pcm.append(Data(count: frames * 2))
            }
            confirmDiscard = pcm.count > Int(VoiceRecording.discardThreshold) * 2 * Self.rate
            peaks.append(peak)
            if peak > 0.0001 { lastSound = pcm.count }
            return pcm.count < limit
        }
    }

    /// The capture call returns only after releasing the microphone, including on error.
    func run() throws -> VoiceRecording {
        guard !lock.withLock({ stopped }) else { throw CancellationError() }
        let status = VoiceCaptureRun(Unmanaged.passUnretained(self).toOpaque()) { context, samples, count in
            let capture = Unmanaged<VoiceCapture>.fromOpaque(context!).takeUnretainedValue()
            return capture.append(samples, count: Int(count)) ? 1 : 0
        }
        return try finish(status)
    }

    func finish(_ status: Int32) throws -> VoiceRecording {
        try lock.withLock {
            defer { pcm = Data(); peaks = []; stopped = true }
            guard !cancelled else { throw CancellationError() }
            let disconnected = status < 0 && MicrophoneFailure(status: status) == .missing && !pcm.isEmpty
            guard status >= 0 || disconnected else { throw MicrophoneFailure(status: status) }
            guard !pcm.isEmpty else { throw MicrophoneFailure.unavailable }
            let voice = LinkVoice(transcript: nil, duration: Double(pcm.count) / Double(2 * Self.rate),
                                  waveform: VoiceMessage.waveform(from: peaks), localeIdentifier: nil)
            return VoiceRecording(wave: VoicePlayback.wave(pcm: pcm, rate: Self.rate, channels: 1),
                                  voice: voice, disconnected: disconnected)
        }
    }
}
