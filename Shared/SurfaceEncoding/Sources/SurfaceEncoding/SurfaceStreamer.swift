// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import SurfaceWire

/// Only fixed, user-facing refusals cross the socket. Guest error bodies are never trusted.
public enum SurfacePasteFailure: Error {
    case clipboardTool
}

/// A surface's live views, a computer's or a noodlet's, as Noodle Computer's `SurfaceStreamer` serves them on the Mac:
/// while anyone watches, it
/// takes the picture on a steady beat, encodes each new one once and pushes it to every viewer. A viewer that joins
/// or asks gets a key frame; one that falls behind misses frames and picks up again at the next key frame. What
/// viewers do comes back on their sockets and reaches the computer in order. Once the picture settles it is looked
/// at only a few times a second, until it changes or a viewer does something. The picture says whether it changed,
/// so an unchanged one is not encoded at all.
@MainActor public final class SurfaceStreamer {
    private struct Viewer {
        let socket: SurfaceSocket
        /// Skipping frames until a key frame, as a new viewer and one that fell behind do.
        var waiting = true
        /// Bits per second the viewer's link takes, once it has said.
        var rate: Double?
    }

    /// Frames a viewer may have queued before it counts as behind.
    static let behind = 3
    public nonisolated static let fps = 30
    /// What a picture takes, until a viewer's link says less.
    public nonisolated static let bitRate = 6_000_000
    /// How often a settled picture is looked at, and how long full pace lasts after a viewer acts.
    private static let settledInterval = Duration.milliseconds(100)
    private static let busyAfterAction = Duration.seconds(1)

    private let capture: @MainActor () async throws -> SurfaceFrame?
    /// A picture's size in points, which viewers give their input in.
    private let points: (SurfaceFrame) -> (Double, Double)
    private let canPaste: @MainActor () -> Bool
    private var pasting = false
    private var pasteAvailable = false
    private var pasteMonitor: Task<Void, Never>?
    private let apply: @MainActor (SurfaceInput) async throws -> Void
    private var viewers: [ObjectIdentifier: Viewer] = [:]
    private var loop: Task<Void, Never>?
    private var sequence: UInt64 = 0
    private var wantsKeyFrame = false
    private var busyUntil = ContinuousClock.now
    private let began = ContinuousClock.now
    private let encoding = EncoderQueue()

    /// `capture` takes the picture, `apply` does what a viewer did.
    public init(capture: @escaping @MainActor () async throws -> SurfaceFrame?,
                points: @escaping (SurfaceFrame) -> (Double, Double) = { (Double($0.width), Double($0.height)) },
                canPaste: @escaping @MainActor () -> Bool = { false },
                apply: @escaping @MainActor (SurfaceInput) async throws -> Void) {
        self.capture = capture
        self.points = points
        self.canPaste = canPaste
        self.apply = apply
    }

    /// Someone is watching, which keeps bots off the surface until they leave.
    public var isWatched: Bool { !viewers.isEmpty }
    /// Told when the first viewer joins and when the last leaves, as on the Mac.
    public var watchingChanged: (@MainActor (Bool) -> Void)?

    /// Starts pushing video to `socket` and taking its viewer's controls, until either side closes it.
    public func attach(_ socket: SurfaceSocket) {
        let id = ObjectIdentifier(socket)
        let first = viewers.isEmpty
        refreshPaste()
        viewers[id] = Viewer(socket: socket)
        if pasteAvailable { socket.send(SurfacePaste.available(true).encoded) }
        if first {
            watchingChanged?(true)
            // The guest can say hello or restart while even the first screen capture is stalled.
            pasteMonitor = Task { [weak self] in
                while self != nil {
                    do { try await Task.sleep(for: Self.settledInterval) } catch { return }
                    self?.refreshPaste()
                }
            }
        }
        wantsKeyFrame = true
        wake()
        if loop == nil { start() }
        Task { [weak self] in
            for await frame in socket.frames {
                guard let control = SurfaceControl(frame) else { continue }
                await self?.handle(control, from: id)
            }
            self?.leave(id)
        }
    }

    private func refreshPaste() {
        let available = canPaste()
        guard available != pasteAvailable else { return }
        pasteAvailable = available
        let frame = SurfacePaste.available(available).encoded
        for viewer in viewers.values { viewer.socket.send(frame) }
    }

    public func stop() {
        pasteMonitor?.cancel()
        pasteMonitor = nil
        loop?.cancel()
        loop = nil
        viewers.values.forEach { $0.socket.close() }
        let watched = isWatched
        viewers = [:]
        if watched { watchingChanged?(false) }
    }

    private func leave(_ id: ObjectIdentifier) {
        guard viewers.removeValue(forKey: id) != nil else { return }
        if viewers.isEmpty {
            pasteMonitor?.cancel()
            pasteMonitor = nil
            watchingChanged?(false)
        }
        encoding.setBitRate(rate)
    }

    private func handle(_ control: SurfaceControl, from id: ObjectIdentifier) async {
        switch control {
        case .input(.paste(let text)):
            guard let socket = viewers[id]?.socket, !socket.isClosed else { return }
            if let reason = SurfacePaste.rejection(for: text) {
                socket.send(SurfacePaste.failed(reason).encoded)
                return
            }
            guard canPaste(), !pasting else {
                socket.send(SurfacePaste.failed("Paste is unavailable right now.").encoded)
                return
            }
            pasting = true
            defer { pasting = false }
            do {
                try await apply(.paste(text))
                wake()
                socket.send(SurfacePaste.accepted.encoded)
            } catch SurfacePasteFailure.clipboardTool {
                socket.send(SurfacePaste.failed("Paste on Ubuntu needs wl-copy (wl-clipboard) on Wayland or xclip on X11.").encoded)
            } catch {
                // Page and guest errors can contain the input. Never relay or log them.
                socket.send(SurfacePaste.failed("Could not paste. Check the focused field and try again.").encoded)
            }
        case .input(let input):
            wake()
            try? await apply(input)
        case .viewport: break
        case .keyFrame, .recover:
            // No recovery frames here: a viewer that lost its place starts again at a key frame.
            viewers[id]?.waiting = true
            wantsKeyFrame = true
            wake()
        case .rate(let bitsPerSecond):
            viewers[id]?.rate = bitsPerSecond
            encoding.setBitRate(rate)
        case .view, .shown:
            break
        }
    }

    /// One encoding serves every viewer, so it goes at the pace of the slowest link.
    private var rate: Int { viewers.values.compactMap(\.rate).min().map { max(250_000, Int($0)) } ?? Self.bitRate }

    private func wake() { busyUntil = .now + Self.busyAfterAction }

    private func start() {
        loop = Task { [weak self] in
            var settled = false
            while let self, !Task.isCancelled, self.isWatched {
                let changed = await self.step()
                if changed { settled = false } else if ContinuousClock.now >= self.busyUntil { settled = true }
                try? await Task.sleep(for: settled ? Self.settledInterval : .milliseconds(1000 / Self.fps))
            }
            self?.loop = nil
        }
    }

    /// Reads the picture and sends what changed; whether anything did.
    private func step() async -> Bool {
        let frame = try? await capture()
        refreshPaste()
        guard let frame else { return false }
        let keyFrame = wantsKeyFrame
        guard frame.changed || keyFrame else { return false }
        wantsKeyFrame = false
        let taken = (ContinuousClock.now - began) / .seconds(1)
        guard let encoded = await encoding.encode(frame, keyFrame: keyFrame, at: taken, rate: rate) else {
            if keyFrame { wantsKeyFrame = true }
            return frame.changed
        }
        send(encoded, size: points(frame))
        return true
    }

    private func send(_ encoded: H264Frame, size: (Double, Double)) {
        sequence += 1
        let packet = SurfacePacket(sequence: sequence, keyFrame: encoded.keyFrame, width: size.0, height: size.1,
                                   parameterSets: encoded.parameterSets, sample: encoded.sample)
        let data = SurfacePacket.encode([packet])
        for (id, viewer) in viewers {
            if viewer.waiting, !encoded.keyFrame { continue }
            if viewer.socket.pending >= Self.behind {
                viewers[id]?.waiting = true
                wantsKeyFrame = true
                continue
            }
            viewers[id]?.waiting = false
            viewer.socket.send(data)
        }
    }
}

/// openh264 on a queue of its own, so encoding a picture never holds the main thread, and made again when the
/// picture's size changes. Nothing touches the encoder except on that queue.
private final class EncoderQueue: @unchecked Sendable {
    private var encoder: H264Encoder?
    private var bitRate = SurfaceStreamer.bitRate
    private let queue = DispatchQueue(label: "surface-encoder", qos: .userInteractive)

    func encode(_ frame: SurfaceFrame, keyFrame: Bool, at time: Double, rate: Int) async -> H264Frame? {
        await withCheckedContinuation { done in
            queue.async { [self] in
                // H.264 takes even sizes: an odd last row or column is left out.
                let width = frame.width & ~1, height = frame.height & ~1
                var fresh = false
                if encoder?.width != width || encoder?.height != height {
                    encoder = try? H264Encoder(width: width, height: height, fps: SurfaceStreamer.fps, bitRate: rate)
                    bitRate = rate
                    fresh = true
                }
                if rate != bitRate { encoder?.setBitRate(rate); bitRate = rate }
                let encoded = try? encoder?.encode(frame.pixels, stride: frame.width * 4, keyFrame: keyFrame || fresh, at: time)
                done.resume(returning: encoded ?? nil)
            }
        }
    }

    func setBitRate(_ rate: Int) {
        queue.async { [self] in
            guard rate != bitRate else { return }
            encoder?.setBitRate(rate)
            bitRate = rate
        }
    }
}
