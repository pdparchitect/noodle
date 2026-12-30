// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVKit
import SwiftUI

/// A noodlet's short video, over and over and without sound. What is behind it shows until it can play.
struct ClipView: NSViewRepresentable {
  @MainActor final class Loop {
    let player = AVQueuePlayer()
    private let looper: AVPlayerLooper
    fileprivate var appears: NSKeyValueObservation?
    init(_ url: URL) { looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url)) }
  }
  let url: URL

  func makeCoordinator() -> Loop { Loop(url) }
  func makeNSView(context: Context) -> AVPlayerView {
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
  static func dismantleNSView(_ view: AVPlayerView, coordinator: Loop) {
    coordinator.player.pause()
    view.player = nil
  }
  func updateNSView(_ view: AVPlayerView, context: Context) {}
}
