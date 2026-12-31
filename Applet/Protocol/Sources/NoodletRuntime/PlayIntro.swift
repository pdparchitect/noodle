// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleBrand
import SwiftUI

/// One clock per opening of Play, even if a display change replaces the shelves.
@MainActor @Observable public final class PlayIntro {
    private(set) var started: Date?
    public private(set) var finished = false

    static let writing = 1.4
    static let rest = 0.5
    static let fade = 0.35
    static var duration: TimeInterval { writing + rest + fade }

    func begin(at now: Date, reduceMotion: Bool) {
        if reduceMotion { skip() }
        if !finished, started == nil { started = now }
    }

    /// A press that skips never also opens a game or leaves the shelves.
    @discardableResult public func skip() -> Bool {
        guard !finished else { return false }
        finished = true
        return true
    }
}

extension View {
    /// Keep the shelves mounted and loading from the first frame. A phone steering
    /// the TV accepts skips too, but only the TV draws the wordmark.
    @MainActor public func playIntro(_ board: PlayBoard, drawsWordmark: Bool = true) -> some View {
        modifier(PlayOpening(board: board, drawsWordmark: drawsWordmark))
    }
}

private struct PlayOpening: ViewModifier {
    let board: PlayBoard
    let drawsWordmark: Bool
    private var intro: PlayIntro { board.intro }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(!intro.finished)
            .allowsHitTesting(intro.finished)
            .overlay { opening }
    }

    @ViewBuilder private var opening: some View {
        if !intro.finished {
            ZStack {
                if drawsWordmark && !reduceMotion {
                    TimelineView(.animation) { tick in
                        let elapsed = max(0, tick.date.timeIntervalSince(intro.started ?? tick.date))
                        let written = UnitCurve.easeInOut.value(at: min(1, elapsed / PlayIntro.writing))
                        let remaining = max(0, min(1, (PlayIntro.duration - elapsed) / PlayIntro.fade))
                        GeometryReader { proxy in
                            let width = min(proxy.size.width * 0.4, 420)
                            Wordmark(progress: written, wordWidth: width)
                                .stroke(.white, style: StrokeStyle(lineWidth: Wordmark.lineWidth(forWordWidth: width),
                                                                  lineCap: .round, lineJoin: .round))
                        }
                        .background(.black)
                        .opacity(1 - UnitCurve.easeOut.value(at: 1 - remaining))
                        .accessibilityLabel("Noodle")
                    }
                } else {
                    Color.clear
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { intro.skip() }
            #if os(iOS)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(phases: .down) { key in
                if key.key == .escape { board.exit() } else { intro.skip() }
                return .handled
            }
            #endif
            .task(id: reduceMotion) {
                let now = Date()
                intro.begin(at: now, reduceMotion: reduceMotion)
                guard !intro.finished, let start = intro.started else { return }
                focused = true
                let remaining = PlayIntro.duration - now.timeIntervalSince(start)
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                intro.skip()
            }
        }
    }
}
