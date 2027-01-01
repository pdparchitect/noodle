// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import SurfaceWire

/// What travels on a surface's channel: `surfaceOpened` as JSON first, a game's controls if it
/// has any, then video as binary packets with the companion's status among them, and the
/// viewer's controls going back the other way.
public enum LinkSurface {
    public enum Message: Equatable, Sendable {
        case opened(session: UUID)
        case packets([SurfacePacket])
        case failed(String)
        case controls(Gamepad)
        /// Why the surface shows nothing new, or nil once it does again.
        case notice(SurfaceNotice?)
        case paste(SurfacePaste)
    }

    /// Packets start with their format byte, never "{" as a JSON event does.
    public static func message(_ frame: Data) -> Message? {
        if frame.first == SurfacePacket.formatByte { return SurfacePacket.decode(frame).map(Message.packets) }
        if let status = SurfaceStatus(frame) { return .notice(status.notice) }
        if let paste = SurfacePaste(frame) { return .paste(paste) }
        switch LinkProtocol.decodeEvent(frame) {
        case .surfaceOpened(let session)?: return .opened(session: session)
        case .surfaceFailed(let reason)?: return .failed(reason)
        case .surfaceControls(let controls)?: return .controls(controls)
        default: return nil
        }
    }

    public static func control(_ control: SurfaceControl) -> Data { control.encoded }

    /// What a viewer shows once its channel has ended: nothing after a picture, else the Hub's
    /// reason when it gave one.
    public static func ending(reason: String?, showing: Bool) -> String? {
        showing ? nil : reason ?? "The Hub could not show this."
    }

    // Windows has no POSIX sockets, so there the relay is not built, as SurfaceSocket is not.
    #if !os(Windows)
    /// Relays a live view between the companion showing it and the device watching it, both
    /// ways and as it happens: video down as the companion encodes it, the person's controls up
    /// in the order they sent them. Video comes only as fast as the device's link takes it, so a
    /// slow link gets less of it rather than getting it late. While the view is open, bots wait.
    public static func relay(_ companion: SurfaceSocket, to stream: any LinkServerStream) {
        let delivery = SurfaceDelivery()
        stream.onFrame { data in
            // How fast the device's link goes is the Hub's to measure, not the device's to say.
            switch SurfaceControl(data) {
            case .shown(let sequence)?:
                // The companion builds recovery frames on what the device has shown.
                delivery.shown(sequence)
                companion.send(data)
            case .input(.paste(let text))?:
                if let reason = SurfacePaste.rejection(for: text) {
                    stream.send(SurfacePaste.failed(reason).encoded)
                } else {
                    companion.send(data)
                }
            case .rate?, nil: break
            case _?: companion.send(data)
            }
        }
        stream.onClose { companion.close() }
        Task {
            await companion.relay(to: stream.send, backlog: { stream.pendingBytes }, delivery: delivery)
            stream.close()
        }
    }

    /// Relays a person's own shell between the computer and their device: what it prints down whole and in order,
    /// unlike video, and what they type up. Output waits while the device's link is behind, so the computer's side
    /// holds it back rather than this queueing it all.
    public static func relayTerminal(_ companion: SurfaceSocket, to stream: any LinkServerStream) {
        stream.onFrame { companion.send($0) }
        stream.onClose { companion.close() }
        Task {
            for await frame in companion.frames {
                while stream.pendingBytes > 1 << 20, !stream.isClosed { try? await Task.sleep(for: .milliseconds(20)) }
                stream.send(frame)
            }
            stream.close()
        }
    }
    #endif
}
