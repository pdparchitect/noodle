// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Metadata belongs to the audio attachment, not a second text message.
public struct VoiceMessage: Codable, Hashable, Sendable {
    public let transcript: String?
    public let duration: TimeInterval
    public let waveform: [Float]
    public let localeIdentifier: String?

    public init(transcript: String?, duration: TimeInterval, waveform: [Float], localeIdentifier: String?) {
        let text = transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transcript = text?.isEmpty == false ? text : nil
        self.duration = duration
        self.waveform = waveform
        self.localeIdentifier = localeIdentifier
    }

    public var isValid: Bool {
        duration.isFinite && duration > 0 && duration <= 660 &&
        waveform.count <= 120 && waveform.allSatisfy { $0.isFinite && (0...1).contains($0) } &&
        (transcript?.utf8.count ?? 0) <= 128_000 && (localeIdentifier?.count ?? 0) <= 100
    }

    /// At most 100 bars, preserving the loudest sample in each part of a recording.
    public static func waveform(from peaks: [Float]) -> [Float] {
        let width = max(1, Int(ceil(Double(peaks.count) / 100)))
        return stride(from: 0, to: peaks.count, by: width).map {
            peaks[$0..<min($0 + width, peaks.count)].max() ?? 0
        }
    }

    public static let messageBody = "Voice message"

    /// Whether a message has text to show: a voice message with nothing but its recordings has none.
    public static func showsText(_ body: String, with attachments: [ConversationAttachment]) -> Bool {
        showsText(body, recordings: attachments.map { $0.voice != nil })
    }

    /// The same, for attachments known only by whether each is a recording, as a Hub sends them.
    public static func showsText(_ body: String, recordings: [Bool]) -> Bool {
        !(body == messageBody && !recordings.isEmpty && recordings.allSatisfy { $0 })
    }
}
