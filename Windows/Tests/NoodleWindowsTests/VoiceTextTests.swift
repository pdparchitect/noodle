// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleWindowsApp

struct VoiceTextTests {
    @Test func onlyCanonicalMonoPCMIsAccepted() {
        let samples = Data(count: 320)
        let wave = VoicePlayback.wave(pcm: samples, rate: 16_000, channels: 1)
        #expect(VoiceText.pcmRange(wave) == 44..<364)
        #expect(VoiceText.pcmRange(VoicePlayback.wave(pcm: samples, rate: 48_000, channels: 1)) == nil)
        #expect(VoiceText.pcmRange(VoicePlayback.wave(pcm: samples, rate: 16_000, channels: 2)) == nil)
        #expect(VoiceText.pcmRange(wave.dropLast()) == nil)
        for index in [0, 4, 8, 12, 16, 20, 28, 32, 34, 36, 40] {
            var bad = wave
            bad[index] ^= 1
            #expect(VoiceText.pcmRange(bad) == nil)
        }
    }

    @Test func declined() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await VoiceText.model(at: file, allowed: false, fetch: { _ in
                Issue.record("Unexpected download")
                return Data()
            })
            Issue.record("Unexpected model")
        } catch { #expect(error is CancellationError) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func invalidDownloadPreservesCache() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = Data([1])
        try previous.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try await VoiceText.model(at: file, allowed: true, fetch: { _ in Data([2]) })
            Issue.record("Accepted invalid model")
        } catch { #expect(try Data(contentsOf: file) == previous) }
    }

    @Test func interruptedDownloadResumesAndRemovalInvalidatesPendingWrite() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let partial = file.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: partial) }
        try Data([1, 2, 3]).write(to: partial)
        do {
            _ = try await VoiceText.model(at: file, allowed: true, fetch: { range in
                #expect(range.lowerBound == 3)
                throw URLError(.networkConnectionLost)
            })
            Issue.record("Unexpected success")
        } catch { #expect(try Data(contentsOf: partial) == Data([1, 2, 3])) }
        do {
            _ = try await VoiceText.model(at: file, allowed: true, fetch: { range in
                #expect(range.lowerBound == 3)
                try VoiceText.remove(at: file)
                return Data(count: range.count)
            })
            Issue.record("Removed model returned")
        } catch { #expect(error is CancellationError) }
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }
}
