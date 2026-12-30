// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVKit
import SwiftUI

/// A noodlet's short video, over and over and without sound. What is behind it shows until it can play.
public struct ClipView {
    @MainActor public final class Loop {
        let player = AVQueuePlayer()
        private let looper: AVPlayerLooper
        fileprivate var appears: NSKeyValueObservation?
        init(_ url: URL) {
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            player.isMuted = true
        }
    }
    let url: URL
    public init(url: URL) { self.url = url }

    @MainActor public func makeCoordinator() -> Loop { Loop(url) }
}

#if os(macOS)
extension ClipView: NSViewRepresentable {
    public func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(), player = context.coordinator.player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspectFill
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
#else
extension ClipView: UIViewRepresentable {
    public final class Screen: UIView {
        public override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    public func makeUIView(context: Context) -> Screen {
        let view = Screen(), player = context.coordinator.player
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        view.alpha = 0
        context.coordinator.appears = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak view] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { UIView.animate(withDuration: 0.25) { view?.alpha = 1 } }
        }
        player.play()
        return view
    }
    public static func dismantleUIView(_ view: Screen, coordinator: Loop) {
        coordinator.player.pause()
        view.playerLayer.player = nil
    }
    public func updateUIView(_ view: Screen, context: Context) {}
}
#endif
