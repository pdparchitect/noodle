// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AVKit
import SwiftUI

/// A noodlet's short video, over and over and without sound. What is behind it shows until it can play.
public struct ClipView: NSViewRepresentable {
    @MainActor public final class Loop {
        let player = AVQueuePlayer()
        private let looper: AVPlayerLooper
        fileprivate var appears: NSKeyValueObservation?
        init(_ url: URL) { looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url)) }
    }
    let url: URL
    public init(url: URL) { self.url = url }

    public func makeCoordinator() -> Loop { Loop(url) }
    public func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(), player = context.coordinator.player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspectFill
        player.isMuted = true
        view.player = player
        view.alphaValue = 0
        context.coordinator.appears = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { view, _ in
            MainActor.assumeIsolated { if view.isReadyForDisplay { view.animator().alphaValue = 1 } }
        }
        player.play()
        return view
    }
    public static func dismantleNSView(_ view: AVPlayerView, coordinator: Loop) {
        coordinator.player.pause()
        view.player = nil
    }
    public func updateNSView(_ view: AVPlayerView, context: Context) {}
}
#endif
