// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletWeb

/// What a host encodes a recording with: pictures as they are filmed, then the sound once filming ends.
@MainActor public protocol NoodletVideoWriter: AnyObject {
    /// Encodes `picture` as frame `frame`, at 30 a second. One that is not `patient` may drop it rather than wait for
    /// the encoder, saying false.
    func append(_ picture: NoodletPicture, at frame: Int64, patient: Bool) async throws -> Bool
    /// Filming has ended: every frame is in, or it failed or was stopped.
    func filmed()
    /// Adds `sound`, interleaved 16-bit stereo at 48 kHz from the first frame, and writes the file.
    func finish(sound: [Int16]) async throws
    func cancel()
}

extension NoodletVideoWriter {
    public func filmed() {}
}

/// How every host films a noodlet, writing what it films with the host's own encoder. On the page's own clock
/// (`NoodletFilm`) every frame is filmed, one after another; a page that cannot be filmed so is recorded as it runs.
/// The page's sound goes where it was heard.
@MainActor public final class NoodletRecorder: NoodletRecording {
    public nonisolated static let framesPerSecond: Int32 = 30
    public nonisolated static let audioRate = 48000.0
    /// A film stopped once its time is up but still owing frames, because filming fell behind real time, gets this
    /// long to finish them.
    private var catchUp: Duration { .seconds(AppletOperation.filmingGrace(for: duration)) }

    public let url: URL
    private let film: NoodletFilm?
    private let writer: any NoodletVideoWriter
    private var task: Task<Void, Never>?
    private var started: ContinuousClock.Instant?
    private var duration = 0.0
    private var frames: Int64 = 0
    /// Where the picture ends, as far as it is filmed.
    private var end: Int64 = 0
    private var latest: Int64?
    private var failure: Error?
    private var sound: [Int16] = []
    private var limit = 0
    public private(set) var isCut = false
    /// A picture that takes this long counts as a freeze.
    var freeze = Duration.seconds(1)
    /// How many pictures did, the longest of them, and where in the video the first is.
    private var frozen: (count: Int, longest: Duration, first: Int64)?
    /// Filmed on the page's own clock.
    private var isFilmed = false

    public var freezes: String? {
        guard let frozen else { return nil }
        return """
            The \(AppletFormat.noun) froze \(frozen.count == 1 ? "once" : "\(frozen.count) times") while it was filmed, for \
            \(frozen.count == 1 ? "" : "up to ")\(frozen.longest.spoken), first at \
            \(Duration.seconds(Double(frozen.first) / Double(Self.framesPerSecond)).spoken) into the video. \
            \(isFilmed ? "Motion is still smooth, but its sound may be out of step." : "The picture stands still there.") \
            Do heavy work before filming, keep each draw short, and film it again.
            """
    }

    /// Counts the picture at `slot` as a freeze if it took too long.
    private func took(_ time: Duration, at slot: Int64) {
        guard time >= freeze else { return }
        frozen = ((frozen?.count ?? 0) + 1, max(frozen?.longest ?? .zero, time), frozen?.first ?? slot)
    }

    public init(url: URL, film: NoodletFilm?, writer: any NoodletVideoWriter) {
        self.url = url
        self.film = film
        self.writer = writer
    }

    /// What a picture `width` by `height` takes a second, as the Mac's recordings take.
    public nonisolated static func bitRate(width: Int, height: Int) -> Int {
        let pixels = Double(width * height) * Double(framesPerSecond)
        return Int(min(max(pixels * 0.4, 2_000_000), 12_000_000))
    }

    public func start(picture: @escaping @MainActor () async throws -> NoodletPicture, duration: Double, take: PageTake? = nil) {
        isCut = take != nil
        limit = Int(((duration + 1) * Self.audioRate).rounded()) * 2
        self.duration = duration
        started = ContinuousClock.now
        task = Task { [weak self, film] in
            if let film, await film.begin(Self.framesPerSecond) {
                self?.isFilmed = true
                await self?.film(film, picture: picture, duration: duration, take: take)
                await film.end()
            } else {
                await self?.live(picture, duration: duration, take: take)
            }
            self?.writer.filmed()
        }
    }

    /// Waits for the recording to end by itself: with its script, or once its time is up. A film that fell behind real
    /// time gets `catchUp` longer.
    public func played() async {
        guard let task else { return }
        let deadline = Task { [duration, catchUp] in
            if (try? await Task.sleep(for: .seconds(duration) + catchUp)) != nil { task.cancel() }
        }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        deadline.cancel()
    }

    /// Every frame, one after another: the page's clock moves on exactly one frame, the page draws it, and the picture
    /// goes in at that frame. A page that takes longer to draw than its frames last is slowed down rather than skipped,
    /// so the video stays smooth; one that draws faster waits, so it never runs ahead of real time and its sound stays
    /// with its picture.
    private func film(
        _ film: NoodletFilm, picture: @MainActor () async throws -> NoodletPicture, duration: Double, take: PageTake?
    ) async {
        let clock = ContinuousClock(), start = clock.now
        let last = Int64((duration * Double(Self.framesPerSecond)).rounded())
        var slot: Int64 = 0
        while !Task.isCancelled, slot < last {
            do {
                var began = clock.now
                if slot > 0 {
                    let wait = Self.wait(before: slot, elapsed: Self.seconds(clock.now - start))
                    if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                    began = clock.now
                    try await film.advance()
                } else {
                    try await take?.begin()
                }
                let shown = try await picture()
                took(clock.now - began, at: slot)
                try await append(shown, at: slot, patient: true)
                slot += 1
                if try await take?.isOver() == true { isCut = false; break }
            } catch is CancellationError { break } catch {
                failure = error
                break
            }
        }
    }

    /// Whatever the page shows as each slot comes round, for a page that cannot be filmed.
    private func live(_ picture: @MainActor () async throws -> NoodletPicture, duration: Double, take: PageTake?) async {
        let rate = Double(Self.framesPerSecond)
        let clock = ContinuousClock(), start = clock.now
        let last = Int64((duration * rate).rounded())
        var slot: Int64 = 0
        while !Task.isCancelled, slot < last {
            do {
                let began = clock.now
                if slot == 0 { try await take?.begin() }
                let shown = try await picture()
                took(clock.now - began, at: slot)
                try await append(shown, at: slot, patient: false)
                if try await take?.isOver() == true { isCut = false; break }
                let elapsed = Self.seconds(clock.now - start)
                slot = Self.slot(after: slot, elapsed: elapsed)
                let remaining = Double(slot) / rate - elapsed
                if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
            } catch is CancellationError { break } catch {
                failure = error
                break
            }
        }
    }

    private func append(_ picture: NoodletPicture, at slot: Int64, patient: Bool) async throws {
        guard try await writer.append(picture, at: slot, patient: patient) else { return }
        frames += 1
        end = Self.end(of: slot, after: latest)
        latest = slot
    }

    /// Where the picture ends when `slot` is its last frame, `previous` being the one before: a video's last frame lasts
    /// as long as the one before it did, so a recording at a few frames a second does not lose its last sound.
    nonisolated static func end(of slot: Int64, after previous: Int64?) -> Int64 {
        slot + max(1, previous.map { slot - $0 } ?? 1)
    }

    /// How long to wait before filming `slot`, `elapsed` seconds into the recording, so the page's clock never runs
    /// ahead of real time.
    nonisolated static func wait(before slot: Int64, elapsed: Double) -> Double {
        max(0, Double(slot) / Double(framesPerSecond) - elapsed)
    }

    /// The slot to capture next, given how long the recording has been running. Taking the next slot that has not
    /// passed keeps the grid even and the recording in real time however slow the capture is.
    nonisolated static func slot(after slot: Int64, elapsed: Double) -> Int64 {
        max(slot + 1, Int64(elapsed * Double(framesPerSecond)) + 1)
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Places interleaved stereo samples where they were heard, `seconds` after the recording started. Pages time
    /// their sound themselves, so a noodlet that starts playing late, or pauses, keeps its place however the samples
    /// arrive.
    public func appendAudio(_ samples: [Int16], at seconds: Double) {
        guard seconds.isFinite, seconds >= 0, samples.count % 2 == 0 else { return }
        let start = Int((seconds * Self.audioRate).rounded()) * 2
        let end = min(start + samples.count, limit)
        guard start < end else { return }
        if sound.count < end { sound += repeatElement(0, count: end - sound.count) }
        sound.replaceSubrange(start..<end, with: samples[..<(end - start)])
    }

    public func finish() async throws {
        // Stopped once its time is up, a film that fell behind still finishes the frames it owes.
        if film != nil, let started, let task, ContinuousClock.now - started >= .seconds(duration) {
            let deadline = Task { [catchUp] in
                try? await Task.sleep(for: catchUp)
                task.cancel()
            }
            await task.value
            deadline.cancel()
        }
        task?.cancel()
        await task?.value
        task = nil
        if let failure {
            writer.cancel()
            throw failure
        }
        guard frames > 0 else {
            writer.cancel()
            throw AppletError("No video frames were captured.")
        }
        // The sound, cut to the picture's length.
        let length = Int((Double(end) / Double(Self.framesPerSecond) * Self.audioRate).rounded()) * 2
        try await writer.finish(sound: Array(sound.prefix(length)))
    }

    public func cancel() {
        task?.cancel()
        task = nil
        writer.cancel()
    }
}
