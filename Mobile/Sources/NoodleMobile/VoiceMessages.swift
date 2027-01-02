// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFoundation
import HubLink
import Observation
import Speech
import SwiftUI

/// Records a voice message and transcribes it on the device as it goes, as Noodle does on the Mac.
/// A recording that could not be transcribed is kept, to retry or send as audio alone.
@MainActor @Observable final class VoiceRecorder {
    enum Phase { case idle, preparing, recording, finishing, ready, failed }
    private(set) var phase: Phase = .idle
    /// The screen stays on while the person speaks and the words are transcribed.
    static func keepsAwake(_ phase: Phase) -> Bool { [.preparing, .recording, .finishing].contains(phase) }
    private(set) var duration: TimeInterval = 0
    private(set) var levels: [Float] = []
    private(set) var liveLevels: [Float] = []
    /// When the microphone started, so the live meter scrolls with the clock rather than with each poll.
    private(set) var recordingStarted = Date()
    private(set) var transcript: String?
    private(set) var error: String?
    private(set) var preparation = "Preparing speech…"
    var isSending = false
    let directory: URL
    var audioURL: URL { directory.appendingPathComponent("recording.caf") }
    var hasAudio: Bool { duration > 0 && FileManager.default.fileExists(atPath: audioURL.path) }
    var metadata: LinkVoice {
        let text = transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        return LinkVoice(transcript: text?.isEmpty == false ? text : nil, duration: duration, waveform: levels,
                         localeIdentifier: localeIdentifier)
    }

    private var localeIdentifier: String?
    @ObservationIgnored private var lease: AppAudio.Lease?
    @ObservationIgnored private var input: (any VoiceInput)?
    private var sink: VoiceAudioSink?
    private var analyzer: SpeechAnalyzer?
    private var results: Task<Void, Never>?
    private var meterTask: Task<Void, Never>?
    private var generation = UUID()
    private var recognitionError: String?
    @ObservationIgnored private let audio: AppAudio.Coordinator

    init(directory: URL, audio: AppAudio.Coordinator = AppAudio.shared) {
        self.directory = directory
        self.audio = audio
    }

    func start() { start(preparing: prepareInput) }

    func start(preparing prepare: @escaping @MainActor (UUID) async throws -> any VoiceInput) {
        guard phase == .idle else { return }
        preparation = "Preparing speech…"
        phase = .preparing
        error = nil
        let token = UUID()
        generation = token
        Task {
            do {
                let input = try await prepare(token)
                try check(token)
                self.input = input
                preparation = "Starting microphone…"
                let lease = audio.acquire(.recording)
                self.lease = lease
                try await lease.run { try input.activate() }
                try check(token)
                try await lease.run { try input.start() }
                try check(token)
                recordingStarted = Date()
                phase = .recording
                meter(token: token)
            } catch {
                guard generation == token else { return }
                await stopEngineAndAnalysis()
                guard generation == token else { return }
                self.error = error.localizedDescription
                phase = .failed
            }
        }
    }

    private func prepareInput(token: UUID) async throws -> any VoiceInput {
        let transcriber = try await prepareTranscriber(token: token)
        guard await AVAudioApplication.requestRecordPermission() else {
            throw VoiceFailure("Microphone access is off. Turn it on for Noodle in Settings > Privacy & Security > Microphone.")
        }
        try check(token)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw VoiceFailure("No supported microphone format is available.")
        }
        try check(token)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stream = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(64))
        let sink = try VoiceAudioSink(url: audioURL, targetFormat: format, continuation: stream.continuation)
        self.sink = sink
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        listen(to: transcriber, token: token)
        try await analyzer.prepareToAnalyze(in: format)
        try check(token)
        try await analyzer.start(inputSequence: stream.stream)
        return Microphone(sink: sink)
    }

    /// Nonisolated so the block doesn't inherit the main actor: the engine calls it on its audio thread.
    nonisolated static func tap(_ node: AVAudioNode, into sink: VoiceAudioSink) {
        node.installTap(onBus: 0, bufferSize: 4096, format: node.outputFormat(forBus: 0)) { buffer, _ in
            sink.consume(buffer)
        }
    }

    private func meter(token: UUID) {
        meterTask = Task {
            while !Task.isCancelled, generation == token, phase == .recording, let sink {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, generation == token else { return }
                let snapshot = sink.snapshot()
                duration = snapshot.duration
                levels = snapshot.waveform
                liveLevels = snapshot.liveWaveform
                // The Mac's limit: eleven minutes at most, ten of recording.
                if snapshot.error != nil || duration >= 600 {
                    Task { await finish() }
                    break
                }
            }
        }
    }

    private func prepareTranscriber(token: UUID) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw VoiceFailure("On-device transcription isn’t available on this device or in its current language.")
        }
        try check(token)
        localeIdentifier = locale.identifier
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try check(token)
            preparation = "Downloading speech model…"
            try await request.downloadAndInstall()
        }
        try check(token)
        preparation = "Starting microphone…"
        return transcriber
    }

    private func listen(to transcriber: SpeechTranscriber, token: UUID) {
        recognitionError = nil
        results = Task {
            var finalized: [String] = []
            do {
                for try await result in transcriber.results {
                    guard generation == token else { return }
                    let text = String(result.text.characters)
                    if result.isFinal { finalized.append(text) }
                    transcript = (finalized + (result.isFinal ? [] : [text])).joined(separator: " ")
                }
                if generation == token { transcript = finalized.joined(separator: " ") }
            } catch {
                if generation == token { recognitionError = error.localizedDescription }
            }
        }
    }

    func finish() async {
        guard phase == .recording else { return }
        phase = .finishing
        meterTask?.cancel()
        let token = generation
        stopCapture()
        await audio.drain()
        guard token == generation else { return }
        if let snapshot = sink?.snapshot() { duration = snapshot.duration; levels = snapshot.waveform }
        await finalizeAnalysis()
    }

    private func finalizeAnalysis() async {
        let current = generation
        let analyzer = analyzer
        let results = results
        // Finishing must not leave a recording stuck.
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard generation == current else { return }
            recognitionError = "Transcription timed out. Your recording is kept."
            await analyzer?.cancelAndFinishNow()
        }
        defer { timeout.cancel() }
        do { try await analyzer?.finalizeAndFinishThroughEndOfInput() } catch {
            guard generation == current else { return }
            recognitionError = recognitionError ?? error.localizedDescription
        }
        await results?.value
        guard generation == current else { return }
        self.analyzer = nil
        self.results = nil
        transcript = metadata.transcript
        if let failure = sink?.snapshot().error { recognitionError = failure }
        if recognitionError != nil || transcript == nil || !hasAudio {
            // A partial or failed transcript is never sent without asking.
            transcript = nil
            error = recognitionError ?? "No speech recognised. Retry transcription or send audio only."
            phase = .failed
        } else {
            error = nil
            phase = .ready
        }
    }

    func retry() async {
        guard phase == .failed, hasAudio else { return }
        let token = generation
        phase = .finishing
        error = nil
        transcript = nil
        sink = nil
        do {
            let transcriber = try await prepareTranscriber(token: token)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer
            listen(to: transcriber, token: generation)
            try await analyzer.start(inputAudioFile: try AVAudioFile(forReading: audioURL), finishAfterFile: false)
            try check(token)
            await finalizeAnalysis()
        } catch {
            guard generation == token else { return }
            await stopEngineAndAnalysis()
            self.error = error.localizedDescription
            phase = .failed
        }
    }

    func discard() async {
        let token = UUID()
        generation = token
        meterTask?.cancel()
        await stopEngineAndAnalysis()
        guard generation == token else { return }
        try? FileManager.default.removeItem(at: audioURL)
        sink = nil
        duration = 0
        levels = []
        liveLevels = []
        transcript = nil
        error = nil
        phase = .idle
    }

    private func stopCapture() {
        if let lease {
            lease.release { [input, sink] in
                input?.stop()
                sink?.finish()
            }
        } else {
            sink?.finish()
        }
        lease = nil
        input = nil
    }

    private func stopEngineAndAnalysis() async {
        stopCapture()
        let analyzer = self.analyzer
        let results = self.results
        self.analyzer = nil
        self.results = nil
        await analyzer?.cancelAndFinishNow()
        results?.cancel()
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
    }
}

protocol VoiceInput: Sendable {
    func activate() throws
    func start() throws
    func stop()
}

/// Only the audio queue creates or touches the engine. A failed start still needs
/// to remove the tap, so store it before asking the system to start.
private final class Microphone: VoiceInput, @unchecked Sendable {
    private let sink: VoiceAudioSink
    private var engine: AVAudioEngine?

    init(sink: VoiceAudioSink) { self.sink = sink }

    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
    }

    func start() throws {
        let engine = AVAudioEngine()
        VoiceRecorder.tap(engine.inputNode, into: sink)
        self.engine = engine
        try engine.start()
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

struct VoiceFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The audio callback owns conversion and writing under one lock. Buffers sent to the
/// transcriber are newly made and never changed after being handed over.
final class VoiceAudioSink: @unchecked Sendable {
    struct Snapshot {
        let duration: Double
        let waveform: [Float]
        let error: String?
        let liveWaveform: [Float]
    }
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private let target: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private var frames: Int64 = 0
    private var peaks: [Float] = []
    private var failure: String?
    private var finished = false
    private var livePeaks: [Float] = []
    private var liveBucketFrames = 0
    private var liveBucketPeak: Float = 0

    init(url: URL, targetFormat: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        target = targetFormat
        self.continuation = continuation
        file = try AVAudioFile(forWriting: url, settings: targetFormat.settings,
                               commonFormat: targetFormat.commonFormat, interleaved: targetFormat.isInterleaved)
    }

    func consume(_ input: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        do {
            // The format the microphone delivers can change with the route, as when headphones connect.
            if converter?.inputFormat != input.format { converter = AVAudioConverter(from: input.format, to: target) }
            guard let converter else { throw VoiceFailure("The microphone audio format couldn’t be converted.") }
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * target.sampleRate / input.format.sampleRate)) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true
                state.pointee = .haveData
                return input
            }
            if let conversionError { throw conversionError }
            guard status != .error else { throw VoiceFailure("Microphone conversion failed.") }
            guard output.frameLength > 0 else { return }
            try file?.write(from: output)
            frames += Int64(output.frameLength)
            appendLiveSamples(output)
            if peaks.count < 20_000 { peaks.append(min(1, Self.peak(output))) }
            if case .dropped = continuation.yield(AnalyzerInput(buffer: output)) {
                failure = "Live transcription fell behind. The recording is kept; retry transcription."
                continuation.finish()
            }
        } catch {
            failure = error.localizedDescription
            continuation.finish()
        }
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        finished = true
        file = nil
        continuation.finish()
    }

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        let width = max(1, Int(ceil(Double(peaks.count) / 100)))
        let waveform = stride(from: 0, to: peaks.count, by: width).map { peaks[$0..<min($0 + width, peaks.count)].max() ?? 0 }
        return Snapshot(duration: Double(frames) / target.sampleRate, waveform: waveform, error: failure, liveWaveform: livePeaks)
    }

    /// A steady 50 ms scale for the live meter, keeping the last 12 seconds.
    private func appendLiveSamples(_ buffer: AVAudioPCMBuffer) {
        let bucketSize = max(1, Int(target.sampleRate * 0.05))
        var offset = 0
        while offset < Int(buffer.frameLength) {
            let end = min(Int(buffer.frameLength), offset + bucketSize - liveBucketFrames)
            liveBucketPeak = max(liveBucketPeak, Self.peak(buffer, frames: offset..<end))
            liveBucketFrames += end - offset
            offset = end
            if liveBucketFrames == bucketSize {
                livePeaks.append(liveBucketPeak)
                if livePeaks.count > 240 { livePeaks.removeFirst(livePeaks.count - 240) }
                liveBucketFrames = 0
                liveBucketPeak = 0
            }
        }
    }

    static func peak(_ buffer: AVAudioPCMBuffer, frames: Range<Int>? = nil) -> Float {
        var peak: Float = 0
        let channels = Int(buffer.format.channelCount)
        let interleaved = buffer.format.isInterleaved
        for channel in 0..<channels {
            for frame in frames ?? 0..<Int(buffer.frameLength) {
                let index = interleaved ? frame * channels + channel : frame
                let plane = interleaved ? 0 : channel
                let sample: Float
                if let values = buffer.floatChannelData { sample = values[plane][index] }
                else if let values = buffer.int16ChannelData { sample = Float(values[plane][index]) / 32768 }
                else if let values = buffer.int32ChannelData { sample = Float(values[plane][index]) / 2147483648 }
                else { continue }
                if sample.isFinite { peak = max(peak, abs(sample)) }
            }
        }
        return min(1, peak)
    }
}

/// Replaces the message field while recording, as on the Mac: discard, the live meter, the time, stop and send.
struct VoiceRecordingBar: View {
    let recorder: VoiceRecorder
    let send: (URL, LinkVoice) async throws -> Void
    @State private var sendError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { Task { await recorder.discard() } } label: {
                    Image(systemName: "xmark").frame(width: 30, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(recorder.isSending)
                .accessibilityLabel("Discard Recording")
                if recorder.phase == .preparing || recorder.phase == .finishing {
                    ProgressView()
                    Text(recorder.phase == .preparing ? recorder.preparation : "Finishing transcription…")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                } else {
                    if recorder.phase == .recording {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        LiveVoiceWaveform(samples: recorder.liveLevels, duration: recorder.duration,
                                          started: recorder.recordingStarted).frame(height: 22)
                    } else {
                        VoiceWaveform(samples: recorder.levels).frame(height: 22)
                    }
                    Text(voiceTime(recorder.duration)).font(.caption.monospacedDigit())
                    if recorder.phase == .recording {
                        Button { Task { await recorder.finish() } } label: {
                            Image(systemName: "stop.fill").frame(width: 30, height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Stop Recording")
                    }
                }
                let cannotSend = recorder.isSending || !(recorder.phase == .recording || recorder.phase == .ready)
                Button { Task { await sendRecording() } } label: {
                    // A white arrow on the accent, as the message send button has.
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                }
                // Explicit colours are not dimmed when disabled, so it is dimmed here.
                .opacity(cannotSend ? 0.5 : 1)
                .disabled(cannotSend)
                .accessibilityLabel("Send Voice Message")
            }
            if let error = sendError ?? recorder.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if recorder.phase == .failed && recorder.hasAudio {
                HStack {
                    Button("Retry Transcription") { Task { await recorder.retry() } }
                    Button("Send Audio Only") { Task { await sendRecording(audioOnly: true) } }
                }
                .font(.subheadline)
                .disabled(recorder.isSending)
            }
        }
    }

    private func sendRecording(audioOnly: Bool = false) async {
        guard !recorder.isSending else { return }
        recorder.isSending = true
        defer { recorder.isSending = false }
        sendError = nil
        if recorder.phase == .recording { await recorder.finish() }
        guard recorder.phase == .ready || (audioOnly && recorder.phase == .failed && recorder.hasAudio) else { return }
        do {
            try await send(recorder.audioURL, recorder.metadata)
            await recorder.discard()
        } catch {
            sendError = error.localizedDescription
        }
    }
}

/// The live meter keeps a fixed time scale, unlike the saved overview.
struct LiveVoiceWaveform: View {
    let samples: [Float]
    var duration: TimeInterval = 0
    var started = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Where the meter is, in 50 ms samples. It follows the clock a quarter of a second behind, so
    /// samples arriving in uneven chunks are already there when they scroll in; it waits for late audio.
    static func position(elapsed: TimeInterval, sampleCount: Int) -> Double {
        min(Double(sampleCount), max(0, (elapsed - 0.25) / 0.05))
    }

    static func bars(samples: [Float], width: CGFloat, height: CGFloat, sampleCount: Int, position: Double) -> [CGRect] {
        let spacing: CGFloat = 5
        let barWidth: CGFloat = 2.5
        return samples.enumerated().compactMap { offset, sample in
            let index = sampleCount - samples.count + offset
            let age = position - Double(index)
            let x = width - CGFloat(age) * spacing
            guard age > 0, x + barWidth > 0, x < width else { return nil }
            // A fixed decibel range shows quiet speech without making silence look loud.
            let amplitude = sample.isFinite ? max(0, min(1, sample)) : 0
            let decibels = 20 * log10(max(0.000001, amplitude))
            let normalized = CGFloat(max(0, min(1, (decibels + 60) / 48)))
            let barHeight = min(height, 2 + max(0, normalized * height - 2) * CGFloat(min(1, age)))
            return CGRect(x: x, y: (height - barHeight) / 2, width: barWidth, height: barHeight)
        }
    }

    var body: some View {
        let sampleCount = max(samples.count, Int(duration / 0.05 + 0.000001))
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.1 : nil)) { timeline in
            Bars(samples: samples, sampleCount: sampleCount,
                 position: Self.position(elapsed: timeline.date.timeIntervalSince(started), sampleCount: sampleCount))
                .fill(.primary.opacity(0.7))
                .clipped()
        }
        .accessibilityLabel("Live microphone waveform")
    }

    private struct Bars: Shape {
        let samples: [Float]
        let sampleCount: Int
        let position: Double

        func path(in rect: CGRect) -> Path {
            Path { path in
                for bar in LiveVoiceWaveform.bars(samples: samples, width: rect.width, height: rect.height,
                                                  sampleCount: sampleCount, position: position) {
                    path.addRoundedRect(in: bar, cornerSize: CGSize(width: 1.25, height: 1.25))
                }
            }
        }
    }
}

struct VoiceWaveform: View, Animatable {
    let samples: [Float]
    var progress: Double = 0
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let count = max(1, min(60, samples.count))
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let value = samples.isEmpty ? 0 : samples[min(samples.count - 1, index * samples.count / count)]
                let height = max(2, CGFloat(sqrt(max(0, min(1, value)))) * size.height)
                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2, width: max(1, step - 2), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 2),
                             with: .color(Double(index) / Double(count) < progress ? .accentColor : .secondary.opacity(0.6)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Where a voice message's recording is on this phone. It is looked for again when it is played,
/// as a recording sent from this phone moves from the queue to the downloaded files once the Hub
/// has it, and a downloaded file can go to make room.
@MainActor @Observable final class VoiceRecordingFile {
    /// Nil until the recording is on the phone.
    private(set) var url: URL?
    @ObservationIgnored private let locate: @MainActor () async throws -> URL

    init(locate: @escaping @MainActor () async throws -> URL) {
        self.locate = locate
    }

    /// Brings the recording down the first time, so it is ready to play.
    func load() async {
        if let found = try? await locate() { url = found }
    }

    /// The recording where it is now.
    func current() async throws -> URL {
        if let url, FileManager.default.fileExists(atPath: url.path) { return url }
        let found = try await locate()
        url = found
        return found
    }
}

/// Accessed only on AppAudio's queue, including seeks and position reads.
private final class VoicePlayer: @unchecked Sendable {
    private let player: AVAudioPlayer

    init(_ url: URL) throws {
        do { player = try AVAudioPlayer(contentsOf: url) } catch { throw VoiceFailure("The recording couldn’t be opened.") }
    }

    func play() throws -> Double {
        if player.currentTime >= player.duration { player.currentTime = 0 }
        guard player.play() else { throw VoiceFailure("The recording couldn’t be played.") }
        return player.currentTime
    }

    func seek(_ fraction: Double) -> Double {
        player.currentTime = min(player.duration, max(0, fraction * player.duration))
        return player.currentTime
    }

    var position: Double? { player.isPlaying ? player.currentTime : nil }

    func stop(rewind: Bool) {
        player.stop()
        if rewind { player.currentTime = 0 }
    }
}

/// Plays one recording at a time, as on the Mac.
@MainActor @Observable final class VoicePlayback {
    private static weak var active: VoicePlayback?
    private var player: VoicePlayer?
    private var loadedURL: URL?
    private var timer: Task<Void, Never>?
    private var lease: AppAudio.Lease?
    private var generation = UUID()
    private(set) var preparing = false
    private(set) var playing = false
    private(set) var position: Double = 0
    private(set) var error: String?

    func toggle(url: URL) async {
        if loadedURL != url { reset() }
        await toggle { url }
    }

    func toggle(_ recording: VoiceRecordingFile) async {
        await toggle { try await recording.current() }
    }

    private func toggle(locate: () async throws -> URL) async {
        if playing || preparing { stop(); return }
        Self.active?.stop()
        Self.active = self
        let token = UUID()
        generation = token
        preparing = true
        error = nil
        do {
            let player = try await open(locate: locate, token: token)
            let lease = AppAudio.acquire(.voiceMessage)
            self.lease = lease
            let current = try await lease.startVoiceMessage { try player.play() }
            guard generation == token else { return }
            position = current
            preparing = false
            playing = true
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    let value = try? await lease.run { player.position }
                    guard !Task.isCancelled, let self, generation == token else { return }
                    guard let value else { stop(rewind: true); return }
                    position = value
                }
            }
        } catch {
            guard generation == token else { return }
            stop()
            if !(error is CancellationError) { self.error = error.localizedDescription }
        }
    }

    /// Reuse an open player if the file moved from the send queue into downloads.
    private func open(locate: () async throws -> URL, token: UUID) async throws -> VoicePlayer {
        if let player { return player }
        let url = try await locate()
        guard generation == token else { throw CancellationError() }
        let found = try await AppAudio.shared.perform { try VoicePlayer(url) }
        guard generation == token else { throw CancellationError() }
        loadedURL = url
        player = found
        return found
    }

    func seek(_ fraction: Double, in recording: VoiceRecordingFile) async {
        let token = generation
        do {
            let player = try await open(locate: { try await recording.current() }, token: token)
            let value = try await AppAudio.shared.perform { player.seek(fraction) }
            guard generation == token else { return }
            position = value
            error = nil
        } catch {
            if generation == token { self.error = error.localizedDescription }
        }
    }

    func stop(rewind: Bool = false) {
        generation = UUID()
        timer?.cancel()
        timer = nil
        lease?.release { [player] in player?.stop(rewind: rewind) }
        lease = nil
        playing = false
        preparing = false
        if rewind { position = 0 }
    }

    func reset() {
        stop(rewind: true)
        player = nil
        loadedURL = nil
        error = nil
    }
}

/// A voice message in the conversation: play, the waveform and the time. Tapping it, anywhere but
/// play, opens its transcript.
struct VoiceMessagePlayer: View {
    let reactionMenu: AttachmentReactionMenu?
    let voice: LinkVoice
    /// While the Hub does not have it yet.
    let upload: HubChats.VoiceMessageUpload?
    @State private var recording: VoiceRecordingFile
    @State private var playback = VoicePlayback()
    @State private var showingTranscript = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `locate` finds the recording on the phone, downloading it the first time.
    init(voice: LinkVoice, reactionMenu: AttachmentReactionMenu? = nil, upload: HubChats.VoiceMessageUpload? = nil,
         locate: @escaping @MainActor () async throws -> URL) {
        self.voice = voice
        self.reactionMenu = reactionMenu
        self.upload = upload
        _recording = State(initialValue: VoiceRecordingFile(locate: locate))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                VoicePlayButton(playback: playback, recording: recording)
                // Playing it shows where it is playing, also while it uploads.
                let uploading = playback.playing ? nil : upload
                VoiceWaveform(samples: voice.waveform, progress: uploading?.progress ?? playback.position / max(voice.duration, 1))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: upload?.progress)
                    // Until the first piece has arrived, only that something is happening.
                    .phaseAnimator(uploading?.stop != nil && uploading?.progress == 0 && !reduceMotion ? [1, 0.45] : [1]) { waveform, opacity in
                        waveform.opacity(opacity)
                    } animation: { _ in .easeInOut(duration: 0.7) }
                    .frame(height: 28)
                    .accessibilityElement()
                    .accessibilityLabel(uploading?.stop == nil ? "Playback position" : "Uploading")
                    .accessibilityValue(uploading?.stop == nil ? voiceTime(playback.position)
                        : (uploading?.progress ?? 0).formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        guard recording.url != nil else { return }
                        let fraction = (playback.position + (direction == .increment ? 5 : -5)) / max(voice.duration, 1)
                        Task { await playback.seek(fraction, in: recording) }
                    }
                    .accessibilityAction(named: "Show Transcript") { showingTranscript = true }
                Text(voiceTime(playback.playing ? playback.position : voice.duration))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.leading, 8)
                if let stop = upload?.stop {
                    Button(action: stop) {
                        Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(width: 32, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop Upload")
                    .padding(.trailing, -12)
                }
            }
            if let error = playback.error { Text(error).font(.caption).foregroundStyle(.red).padding(.leading, 8) }
        }
        // Play's 44-point target stands in for most of the bubble's leading and vertical margins.
        .padding(.leading, 4).padding(.trailing, 12).padding(.vertical, 1)
        .frame(width: 250)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture { showingTranscript = true }
        .contextMenu {
            reactionMenu
            Button("Show Transcript", systemImage: "text.quote") { showingTranscript = true }
        }
        .sheet(isPresented: $showingTranscript) {
            VoiceTranscriptSheet(recording: recording, voice: voice, playback: playback)
                .presentationDetents([.medium, .large])
        }
        .task { await recording.load() }
        .onDisappear { playback.stop() }
    }
}

/// Plays and pauses a recording, once it is on the phone.
struct VoicePlayButton: View {
    let playback: VoicePlayback
    let recording: VoiceRecordingFile

    var body: some View {
        Button { Task { await playback.toggle(recording) } } label: {
            Group {
                if playback.preparing { ProgressView() }
                else { Image(systemName: playback.playing ? "pause.fill" : "play.fill") }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(recording.url == nil)
        .accessibilityLabel(playback.preparing ? "Cancel playback" : playback.playing ? "Pause voice message" : "Play voice message")
    }
}

/// A voice message's transcript matched to its recording. Transcripts have no word timings,
/// so the match is by proportion: a fraction of the recording is the same fraction of the
/// transcript's characters, and the sentence holding that character is the one being said.
struct VoiceTranscriptText: Equatable {
    static let missing = "No transcript was made for this voice message."
    let text: String
    /// Each sentence without the spaces after it, in order.
    let sentences: [Range<String.Index>]
    /// Where each sentence starts, in characters.
    let starts: [Int]
    let count: Int

    /// Nil when nothing was transcribed.
    init?(_ transcript: String?) {
        guard let text = transcript?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        var sentences: [Range<String.Index>] = [], starts: [Int] = []
        var offset = 0, counted = text.startIndex
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
            offset += text.distance(from: counted, to: range.lowerBound)
            counted = range.lowerBound
            var end = range.upperBound
            while end > range.lowerBound, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
            guard end > range.lowerBound else { return }
            sentences.append(range.lowerBound..<end)
            starts.append(offset)
        }
        if sentences.isEmpty { sentences = [text.startIndex..<text.endIndex]; starts = [0] }
        self.text = text; self.sentences = sentences; self.starts = starts; count = text.count
    }

    /// The sentence being said at a fraction of the recording.
    func sentence(at fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        let offset = Int((min(1, max(0, fraction)) * Double(count)).rounded())
        return starts.lastIndex { $0 <= offset } ?? 0
    }

    /// How far into the recording a sentence starts.
    func fraction(of sentence: Int) -> Double {
        guard starts.indices.contains(sentence), count > 0 else { return 0 }
        return Double(starts[sentence]) / Double(count)
    }
}

/// Splits a transcript once rather than on every tick of playback.
@MainActor final class VoiceTranscriptSplit {
    private var source: String??
    private var value: VoiceTranscriptText?

    func callAsFunction(_ transcript: String?) -> VoiceTranscriptText? {
        if source != .some(transcript) { source = .some(transcript); value = VoiceTranscriptText(transcript) }
        return value
    }
}

/// The transcript as selectable text. Each sentence is a link that plays from it, and the one
/// being played is marked.
struct VoiceTranscriptBody: View {
    static let scheme = "noodle-transcript-sentence"
    let transcript: VoiceTranscriptText
    let highlighted: Int?

    var body: some View {
        Text(attributed)
            .textSelection(.enabled)
            // Sentences read as plain text, not as links.
            .tint(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var attributed: AttributedString {
        var result = AttributedString(transcript.text)
        for (index, sentence) in transcript.sentences.enumerated() {
            guard let range = Range(sentence, in: result) else { continue }
            result[range].link = URL(string: "\(Self.scheme):\(index)")
            if index == highlighted { result[range].swiftUI.backgroundColor = Color.accentColor.opacity(0.28) }
        }
        return result
    }

    static func sentence(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}

/// A waveform that tapping or dragging moves through the recording.
struct VoiceSeekingWaveform: View {
    let samples: [Float]
    let progress: Double
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { geometry in
            VoiceWaveform(samples: samples, progress: progress)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    seek(drag.location.x / max(geometry.size.width, 1))
                })
        }
    }
}

/// A voice message's transcript with its recording to play and move through, and the sentence
/// being played marked. It shares the message's playback, so both show the same. It opens before
/// the recording has downloaded, since the transcript comes with the message; play and seeking
/// wait for the recording.
struct VoiceTranscriptSheet: View {
    let recording: VoiceRecordingFile
    let voice: LinkVoice
    let playback: VoicePlayback
    @Environment(\.dismiss) private var dismiss
    @State private var split = VoiceTranscriptSplit()
    @State private var scroll = ScrollPosition()
    @State private var textHeight: CGFloat = 0
    @State private var visible = CGRect.zero

    var body: some View {
        let transcript = split(voice.transcript)
        let fraction = playback.position / max(voice.duration, 1)
        // A recording that has not been played or moved through has no place in the text yet.
        let highlighted = transcript.flatMap { playback.playing || playback.position > 0 ? $0.sentence(at: fraction) : nil }
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 2) {
                    VoicePlayButton(playback: playback, recording: recording)
                    VoiceSeekingWaveform(samples: voice.waveform, progress: fraction) { value in
                        Task { await playback.seek(value, in: recording) }
                    }
                    .frame(height: 36)
                    .disabled(recording.url == nil)
                    .accessibilityElement()
                    .accessibilityLabel("Playback position")
                    .accessibilityValue(voiceTime(playback.position))
                    .accessibilityAdjustableAction { direction in
                        guard recording.url != nil else { return }
                        let fraction = (playback.position + (direction == .increment ? 5 : -5)) / max(voice.duration, 1)
                        Task { await playback.seek(fraction, in: recording) }
                    }
                    Text("\(voiceTime(playback.position)) / \(voiceTime(voice.duration))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.leading, 8)
                }
                .padding(.leading, 8).padding(.trailing)
                if let error = playback.error { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal) }
                if let transcript {
                    ScrollView {
                        VoiceTranscriptBody(transcript: transcript, highlighted: highlighted)
                            .padding(.horizontal)
                            .padding(.bottom)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                    }
                    .scrollPosition($scroll)
                    .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in visible = rect }
                    .environment(\.openURL, OpenURLAction { link in
                        guard let index = VoiceTranscriptBody.sentence(in: link) else { return .systemAction }
                        if recording.url != nil { Task { await playback.seek(transcript.fraction(of: index), in: recording) } }
                        return .handled
                    })
                    .onChange(of: highlighted) { _, index in reveal(index, in: transcript) }
                } else {
                    Text(VoiceTranscriptText.missing).foregroundStyle(.secondary).padding(.horizontal)
                }
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let transcript {
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = transcript.text }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
    }

    /// Scrolls the marked sentence into view, at about where it falls in the text.
    private func reveal(_ index: Int?, in transcript: VoiceTranscriptText) {
        guard let index, textHeight > visible.height, visible.height > 0 else { return }
        let y = transcript.fraction(of: index) * textHeight
        guard y < visible.minY + 8 || y > visible.maxY - 32 else { return }
        withAnimation { scroll.scrollTo(y: min(textHeight - visible.height, max(0, y - visible.height / 3))) }
    }
}

func voiceTime(_ duration: Double) -> String {
    let seconds = duration.isFinite ? max(0, Int(duration)) : 0
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}
