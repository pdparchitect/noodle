// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Crypto
import Foundation
import FoundationNetworking
import HubLink
import WinSDK

enum VoiceText {
    static let key = "VoiceText.whisperBase"
    static let source = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin")!
    static let checksum = "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"

    static func verified(_ data: Data) -> Bool {
        data.count == size && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == checksum
    }

    static let size = 147_951_465
    @MainActor static var file: URL { HubSource.folder.appendingPathComponent("Speech/ggml-base.bin") }
    @MainActor static var choice: Bool? { UserDefaults.standard.object(forKey: key) as? Bool }

    // Invalidate any outstanding range request before deleting either file.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var generation = 0

    @MainActor static func setEnabled(_ enabled: Bool) throws {
        UserDefaults.standard.set(enabled, forKey: key)
        UserDefaults.standard.synchronize()
        if !enabled { try remove(at: file) }
    }

    static func remove(at file: URL) throws {
        try lock.withLock {
            generation += 1
            for item in [file, file.appendingPathExtension("part")] where FileManager.default.fileExists(atPath: item.path) {
                try FileManager.default.removeItem(at: item)
            }
        }
    }

    // The network request receives only a byte range, never audio or message metadata.
    typealias Fetch = @Sendable (Range<Int>) async throws -> Data
    static func model(at file: URL, allowed: Bool, fetch: Fetch? = nil,
                      progress: @Sendable (Int) async -> Void = { _ in }) async throws -> Data {
        guard allowed else { throw CancellationError() }
        let ticket = lock.withLock { generation }
        if let data = try? Data(contentsOf: file), verified(data) { return data }
        let partial = file.appendingPathExtension("part")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var offset = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if offset > size { offset = 0 }
        while offset < size {
            try Task.checkCancellation()
            guard lock.withLock({ generation == ticket }) else { throw CancellationError() }
            await progress(offset)
            let range = offset..<min(size, offset + 8 * 1024 * 1024)
            let bytes: Data
            if let fetch { bytes = try await fetch(range) }
            else { bytes = try await download(range, session: session) }
            guard bytes.count == range.count else { throw URLError(.badServerResponse) }
            try lock.withLock {
                try Task.checkCancellation()
                guard generation == ticket else { throw CancellationError() }
                if offset == 0 {
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try bytes.write(to: partial, options: .atomic)
                } else {
                    let handle = try FileHandle(forWritingTo: partial)
                    defer { try? handle.close() }
                    guard try handle.seekToEnd() == UInt64(offset) else { throw CancellationError() }
                    try handle.write(contentsOf: bytes)
                }
            }
            offset = range.upperBound
        }
        await progress(size)
        let data = try Data(contentsOf: partial)
        let valid = verified(data)
        try lock.withLock {
            try Task.checkCancellation()
            guard generation == ticket else { throw CancellationError() }
            guard valid else {
                try FileManager.default.removeItem(at: partial)
                throw URLError(.cannotDecodeContentData)
            }
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            try FileManager.default.moveItem(at: partial, to: file)
        }
        return data
    }

    private static func download(_ range: Range<Int>, session: URLSession) async throws -> Data {
        var request = URLRequest(url: source)
        let bounds = "\(range.lowerBound)-\(range.upperBound - 1)"
        request.setValue("bytes=\(bounds)", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              http.value(forHTTPHeaderField: "Content-Range") == "bytes \(bounds)/\(size)"
        else { throw URLError(.badServerResponse) }
        return data
    }

    private typealias Engine = @convention(c) (UnsafeRawPointer, Int, UnsafePointer<Int16>, Int32, Int32,
        @convention(c) (UnsafeMutableRawPointer) -> Bool,
        @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, UnsafePointer<CChar>?) -> Void,
        UnsafeMutableRawPointer) -> Bool

    private final class Output {
        var text = ""
        var language: String?
    }

    static func recognize(_ recording: VoiceRecording, model: Data) async -> VoiceRecording? {
        let file = URL(fileURLWithPath: Updater.programPath).deletingLastPathComponent().appendingPathComponent("NoodleSpeech.dll")
        guard !Task.isCancelled, recording.wave.count > 44,
              let module = LoadLibraryExW(file.path.wide, nil, DWORD(LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32))
        else { return nil }
        defer { FreeLibrary(module) }
        guard let symbol = GetProcAddress(module, "NoodleTranscribe") else { return nil }
        let run = unsafeBitCast(symbol, to: Engine.self)
        let output = Output()
        let ok = model.withUnsafeBytes { bytes in
            recording.wave.withUnsafeBytes { wave in
                guard let base = bytes.baseAddress, let pcm = wave.baseAddress else { return false }
                return run(base, bytes.count, pcm.advanced(by: 44).assumingMemoryBound(to: Int16.self),
                           Int32((wave.count - 44) / 2), Int32(ProcessInfo.processInfo.activeProcessorCount),
                           { _ in Task.isCancelled }, { context, text, language in
                    let result = Unmanaged<Output>.fromOpaque(context).takeUnretainedValue()
                    result.text = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
                    result.language = language.map { String(cString: $0) }
                }, Unmanaged.passUnretained(output).toOpaque())
            }
        }
        guard ok, !Task.isCancelled, !output.text.isEmpty else { return nil }
        var voice = recording.voice
        voice.transcript = output.text
        voice.localeIdentifier = output.language
        return VoiceRecording(wave: recording.wave, voice: voice, disconnected: recording.disconnected)
    }
}
