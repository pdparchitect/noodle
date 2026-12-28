// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleWindowsApp

/// Voice messages from a Mac or a phone are Core Audio files of linear PCM, which play on Windows as WAV.
struct VoicePlaybackTests {
    private func caf(format: String = "lpcm", rate: Double = 16_000, flags: UInt32, bits: UInt32, samples: [UInt8],
                     dataSize: Int64? = nil) -> Data {
        func big<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0) } }
        var bytes = Array("caff".utf8) + big(UInt16(1)) + big(UInt16(0))
        bytes += Array("desc".utf8) + big(Int64(32)) + big(rate.bitPattern) + Array(format.utf8) + big(flags)
        bytes += big(UInt32(bits / 8)) + big(UInt32(1)) + big(UInt32(1)) + big(bits)
        bytes += Array("data".utf8) + big(dataSize ?? Int64(4 + samples.count)) + big(UInt32(0)) + samples
        return Data(bytes)
    }

    private func pcm(_ wave: Data) -> [Int16] {
        let bytes = [UInt8](wave.dropFirst(44))
        return stride(from: 0, to: bytes.count - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
    }

    /// The Mac records 32-bit floats, little-endian; they become 16-bit samples at the same rate.
    @Test func floatRecordingsBecomeWave() throws {
        let floats: [Float] = [0, 0.5, -1, 2]
        let samples = floats.flatMap { value in withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) } }
        let wave = try #require(VoicePlayback.wave(fromCAF: caf(flags: 3, bits: 32, samples: samples)))
        #expect(wave.starts(with: Array("RIFF".utf8)))
        #expect(pcm(wave) == [0, 16383, -32767, 32767])
        #expect(VoicePlayback.duration(ofWave: wave) == 4.0 / 16_000)
    }

    /// Big-endian 16-bit samples, and a data chunk that runs to the end of the file.
    @Test func integerRecordingsBecomeWave() throws {
        let wave = try #require(VoicePlayback.wave(fromCAF: caf(flags: 0, bits: 16, samples: [0x01, 0x02, 0xFF, 0xFE], dataSize: -1)))
        #expect(pcm(wave) == [0x0102, -2])
    }

    /// What isn't linear PCM, such as AAC, or isn't a Core Audio file, is left to the app Windows opens it with.
    @Test func otherAudioIsLeftAlone() {
        #expect(VoicePlayback.wave(fromCAF: caf(format: "aac ", flags: 0, bits: 16, samples: [0, 0])) == nil)
        #expect(VoicePlayback.wave(fromCAF: Data("ID3 not a caf".utf8)) == nil)
    }

    /// Play, stop, play again: the end of the first run, which was stopped, leaves the second playing until its own end.
    /// Nothing plays here: the sound is not started.
    @MainActor @Test func aStoppedRunsEndDoesNotCutTheNextOneShort() async throws {
        let started = VoicePlayback.start
        VoicePlayback.start = { _ in true }
        defer {
            VoicePlayback.stop()
            VoicePlayback.start = started
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: file) }
        let silence = [UInt8](repeating: 0, count: 16_000 * 4)
        try caf(flags: 3, bits: 32, samples: silence).write(to: file)
        let id = UUID()
        #expect(await VoicePlayback.play(id, file: file) {})
        let first = try #require(VoicePlayback.run)
        VoicePlayback.stop()
        #expect(await VoicePlayback.play(id, file: file) {})

        VoicePlayback.finished(first)

        #expect(VoicePlayback.isPlaying(id))
        VoicePlayback.finished(try #require(VoicePlayback.run))
        #expect(!VoicePlayback.isPlaying(id))
    }
}
