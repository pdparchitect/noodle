// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WinSDK

/// Plays a voice message in the app, one at a time, as the Mac's player does. Noodle on a Mac and on a phone records
/// them as Core Audio files of linear PCM, which Windows cannot play, so they are turned into WAV in memory first and
/// played with Windows' own PlaySound; a WAV file plays as it is.
@MainActor enum VoicePlayback {
    /// The recording playing: its run, which only its own end may stop, and what to tell once it stops.
    private static var playing: (id: Foundation.UUID, run: Int, stopped: () -> Void)?
    private static var runs = 0
    /// Ends the run playing once its sound has played, until it stops some other way.
    private static var ending: Task<Void, Never>?
    private static var sound: UnsafeMutableRawBufferPointer?
    /// Starts a sound kept in memory; tests play nothing.
    static var start: (UnsafeMutableRawBufferPointer) -> Bool = { memory in
        PlaySoundW(memory.baseAddress?.assumingMemoryBound(to: WCHAR.self), nil, DWORD(SND_MEMORY | SND_ASYNC | SND_NODEFAULT))
    }

    static func isPlaying(_ id: Foundation.UUID) -> Bool { playing?.id == id }
    static var isPlaying: Bool { playing != nil }
    /// The run playing, for tests.
    static var run: Int? { playing?.run }

    /// Plays the recording, stopping any other; false when Windows cannot play it here. The recording is read and turned
    /// into WAV off the main thread, as one of several minutes takes a moment.
    static func play(_ id: Foundation.UUID, file: URL, stopped: @escaping () -> Void) async -> Bool {
        stop()
        guard let (wave, seconds) = await Task.detached(operation: { () -> (Data, Double)? in
            guard let data = try? Data(contentsOf: file),
                  let wave = data.starts(with: Array("RIFF".utf8)) ? data : wave(fromCAF: data),
                  let seconds = duration(ofWave: wave) else { return nil }
            return (wave, seconds)
        }).value else { return false }
        return play(id, wave: wave, seconds: seconds, stopped: stopped)
    }

    static func play(_ id: Foundation.UUID, wave: Data, seconds: Double, stopped: @escaping () -> Void) -> Bool {
        // Another started meanwhile goes first.
        stop()
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: wave.count, alignment: 8)
        wave.copyBytes(to: memory)
        guard start(memory) else {
            memory.deallocate()
            return false
        }
        runs += 1
        let run = runs
        sound = memory
        playing = (id, run, stopped)
        ending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds + 0.2))
            guard !Task.isCancelled else { return }
            finished(run)
        }
        return true
    }

    /// A run's sound has played: it stops, unless it already did and another plays now.
    static func finished(_ run: Int) {
        if playing?.run == run { stop() }
    }

    static func stop() {
        ending?.cancel()
        ending = nil
        guard let current = playing else { return }
        playing = nil
        _ = PlaySoundW(nil, nil, 0)
        sound?.deallocate()
        sound = nil
        current.stopped()
    }

    /// A Core Audio file of linear PCM as a 16-bit WAV, as Windows plays it; nil for anything else, such as AAC.
    nonisolated static func wave(fromCAF data: Data) -> Data? {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ count: Int) -> UInt64? {
            guard at >= 0, at + count <= bytes.count else { return nil }
            return bytes[at..<at + count].reduce(0) { $0 << 8 | UInt64($1) }
        }
        guard bytes.count > 8, bytes.starts(with: Array("caff".utf8)) else { return nil }
        var at = 8
        var format: (rate: Double, float: Bool, little: Bool, channels: Int, bits: Int)?
        var samples: ArraySlice<UInt8>?
        while at + 12 <= bytes.count {
            let type = String(decoding: bytes[at..<at + 4], as: UTF8.self)
            guard let raw = number(at + 4, 8) else { return nil }
            let start = at + 12
            // A data chunk of unknown size runs to the end of the file.
            let size = Int64(bitPattern: raw) < 0 ? bytes.count - start : Int(min(raw, UInt64(bytes.count - start)))
            if type == "desc", size >= 32, let rate = number(start, 8), let flags = number(start + 12, 4),
               let channels = number(start + 24, 4), let bits = number(start + 28, 4) {
                guard String(decoding: bytes[start + 8..<start + 12], as: UTF8.self) == "lpcm" else { return nil }
                format = (Double(bitPattern: rate), flags & 1 != 0, flags & 2 != 0, Int(channels), Int(bits))
            } else if type == "data", size >= 4 {
                samples = bytes[start + 4..<start + size]
            }
            at = start + size
        }
        guard let format, let samples, format.rate > 0, (1...8).contains(format.channels),
              [16, 24, 32].contains(format.bits) || (format.float && format.bits == 64) else { return nil }
        let width = format.bits / 8
        var pcm: [UInt8] = []
        pcm.reserveCapacity(samples.count / width * 2)
        var index = samples.startIndex
        while index + width <= samples.endIndex {
            var value: UInt64 = 0
            for offset in 0..<width {
                let byte = UInt64(samples[format.little ? index + width - 1 - offset : index + offset])
                value = value << 8 | byte
            }
            let sample: Int16
            if format.float {
                let level = width == 4 ? Double(Float(bitPattern: UInt32(value))) : Double(bitPattern: value)
                sample = Int16(max(-1, min(1, level.isFinite ? level : 0)) * 32767)
            } else {
                // The top 16 bits of a signed sample.
                sample = Int16(truncatingIfNeeded: value >> UInt64(format.bits - 16))
            }
            pcm.append(UInt8(truncatingIfNeeded: sample))
            pcm.append(UInt8(truncatingIfNeeded: sample >> 8))
            index += width
        }
        return wave(pcm: Data(pcm), rate: Int(format.rate), channels: format.channels)
    }

    nonisolated static func wave(pcm: Data, rate: Int, channels: Int) -> Data {
        func little(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        let block = channels * 2
        var wave = Array("RIFF".utf8) + little(36 + pcm.count, 4) + Array("WAVEfmt ".utf8) + little(16, 4)
        wave += little(1, 2) + little(channels, 2) + little(rate, 4) + little(rate * block, 4) + little(block, 2) + little(16, 2)
        wave += Array("data".utf8) + little(pcm.count, 4)
        return Data(wave) + pcm
    }

    /// How long a WAV of PCM plays, in seconds.
    nonisolated static func duration(ofWave data: Data) -> Double? {
        let bytes = [UInt8](data)
        func little(_ at: Int, _ count: Int) -> Int? {
            guard at + count <= bytes.count else { return nil }
            return (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << ($1 * 8) }
        }
        guard bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)) else { return nil }
        var at = 12
        var byteRate: Int?
        while at + 8 <= bytes.count, let size = little(at + 4, 4) {
            let type = String(decoding: bytes[at..<at + 4], as: UTF8.self)
            if type == "fmt " { byteRate = little(at + 16, 4) }
            if type == "data", let byteRate, byteRate > 0 { return Double(min(size, bytes.count - at - 8)) / Double(byteRate) }
            at += 8 + size + size % 2
        }
        return nil
    }
}
