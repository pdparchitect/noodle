// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

/// A stream belongs to one opening of Desktop. A retry always gets a new channel and decoder.
struct LiveStream {
    let frames: AsyncThrowingStream<Data, Error>
    let send: (Data) -> Void
    let cancel: () -> Void
}

@MainActor final class LiveSession {
    private var stream: LiveStream?
    private var closed = false
    private var reader: Task<Void, Never>?
    private(set) var picture: LivePicture?
    private(set) var failure: String?
    private(set) var notice: SurfaceNotice?
    private(set) var pasteAvailable = false
    private(set) var pastePending = false
    private(set) var pasteProblem: String?
    var changed: (() -> Void)?
    private(set) lazy var gamepad = LiveGamepad { [weak self] in self?.send(.input($0)) }
    var size: CGSize = .zero {
        didSet { if oldValue != size { reportSize() } }
    }

    func start(on pairing: HubPairing, request: LinkRequest) {
        reader = Task {
            do {
                let channel = try await pairing.channel(request)
                await follow(LiveStream(frames: channel.frames, send: channel.send, cancel: channel.cancel))
            } catch {
                if !closed { fail(error.localizedDescription) }
            }
        }
    }

    func close() {
        closed = true
        resetPaste()
        changed = nil
        gamepad.controls = nil
        stream?.cancel()
        stream = nil
        reader?.cancel()
        reader = nil
        picture = nil
    }

    private func fail(_ reason: String) {
        failure = reason
        picture = nil
        notice = nil
        changed?()
    }

    func send(_ control: SurfaceControl) { stream?.send(LinkSurface.control(control)) }

    // A clipboard owner can delay rendering. Check the focused view and this channel again
    // after reading, and keep no copy for a retry or a new connection.
    func paste(focused: () -> Bool, read: () -> String?) {
        guard !closed, picture != nil, focused(), !pastePending else { return }
        defer { changed?() }
        guard pasteAvailable else {
            pasteProblem = "Paste isn’t available on this connection."
            return
        }
        let text = read()
        guard !closed, stream != nil, picture != nil, pasteAvailable, focused() else { return }
        guard let text else {
            pasteProblem = "Couldn’t read text from the clipboard."
            return
        }
        if let reason = SurfacePaste.rejection(for: text) {
            pasteProblem = reason
            return
        }
        pasteProblem = nil
        pastePending = true
        send(.input(.paste(text)))
    }

    private func resetPaste() {
        pasteAvailable = false
        pastePending = false
        pasteProblem = nil
    }

    private func reportSize() {
        guard size.width > 0, size.height > 0 else { return }
        send(.view(width: size.width, height: size.height))
    }

    func follow(_ channel: LiveStream) async {
        guard !closed else { return channel.cancel() }
        resetPaste()
        stream = channel
        let worker = VideoWorker()
        defer {
            resetPaste()
            gamepad.controls = nil
            worker.stop()
            stream?.cancel()
            stream = nil
            reader = nil
        }
        var requestedKeyFrame = false
        var expectedSequence: UInt64?
        var askedForFirstPicture = false
        do {
            for try await frame in channel.frames {
                guard !closed else { return }
                switch LinkSurface.message(frame) {
                case .opened?: reportSize()
                case .failed(let reason)?: return fail(reason)
                case .controls(let layout)?: gamepad.controls = layout
                case .paste(let reply)?:
                    switch reply {
                    case .available(let available):
                        pasteAvailable = available
                        if !available && pastePending {
                            pastePending = false
                            pasteProblem = "Paste is no longer available."
                        } else if available && !pastePending {
                            pasteProblem = nil
                        }
                    case .accepted:
                        pastePending = false
                    case .failed(let reason):
                        pastePending = false
                        pasteProblem = reason
                    }
                    changed?()
                case .notice(let value)?:
                    notice = value
                    changed?()
                case .packets(let packets)?:
                    for packet in packets {
                        if packet.keyFrame {
                            requestedKeyFrame = false
                        } else if requestedKeyFrame {
                            continue
                        } else if expectedSequence == nil || (!packet.recovery && expectedSequence != packet.sequence) {
                            // Media Foundation needs an initial key frame even for a recovery packet.
                            requestedKeyFrame = true
                            send(.keyFrame)
                            continue
                        }
                        expectedSequence = packet.sequence &+ 1
                        do {
                            let next = try await worker.decode(packet)
                            guard !closed else { return }
                            if let next {
                                picture = next
                                changed?()
                            } else if packet.keyFrame, picture == nil, !askedForFirstPicture {
                                // A decoder may buffer its first sample. A still desktop might send no other frame.
                                askedForFirstPicture = true
                                send(.keyFrame)
                            }
                        } catch {
                            guard !closed else { return }
                            if packet.keyFrame { throw error }
                            requestedKeyFrame = true
                            send(.keyFrame)
                        }
                    }
                case nil:
                    if case .failure(let reason)? = try? LinkProtocol.decodeResponse(frame) { return fail(reason) }
                }
            }
            if !closed { fail(LinkSurface.ending(reason: nil, showing: picture != nil) ?? "The live view ended.") }
        } catch {
            if !closed { fail(error.localizedDescription) }
        }
    }
}
