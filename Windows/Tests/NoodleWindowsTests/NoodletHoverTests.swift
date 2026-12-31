// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleWindowsApp

@MainActor @Suite(.serialized) struct NoodletHoverTests {
    private let clip = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sample.mp4")

    @Test func noRequestWhenMotionIsOffOrThePointerPassesBy() async {
        let hover = NoodletHover()
        var loads = 0
        for animations in [false, true] {
            let run = hover.enter(animations: { animations }, load: { loads += 1; return nil },
                                  display: { _ in false }, play: { _, _ in Issue.record("unexpected playback") })
            #expect((run != nil) == animations)
            hover.leave()
            await run?.value
        }
        #expect(loads == 0)
    }

    @Test func noClipForMissingOrChangedPreviewOrDeletedCard() async {
        let hover = NoodletHover()
        var seen: [String] = [], asked: [String] = []
        for revision in [nil, "", "changed", "deleted", "denied", "lost", "no picture"] as [String?] {
            var present = revision != "deleted"
            let card = NoodletCardPreview(title: "Game", image: Data(), revision: revision, current: { present }, clip: {
                asked.append($0)
                if $0 == "denied" { throw CancellationError() }
                if $0 == "changed" { return nil }
                present = false
                return clip
            })
            await hover.enter(delay: .zero, animations: { true }, load: { card }, display: {
                seen.append($0.revision ?? "missing")
                return revision != "no picture"
            }, play: { _, _ in Issue.record("unexpected playback") })?.value
        }
        #expect(seen == ["missing", "", "changed", "denied", "lost", "no picture"])
        #expect(asked == ["changed", "denied", "lost"])
    }

    @Test func leavingOrChangingMotionDuringLoadingIgnoresLateResponse() async {
        let hover = NoodletHover()
        var enabled = true
        for leave in [true, false] {
            let card = NoodletCardPreview(title: "Game", image: Data(), revision: "1", current: { true }, clip: { _ in
                if leave { hover.leave() } else { enabled = false }
                return clip
            })
            await hover.enter(delay: .zero, animations: { enabled }, load: { card }, display: { _ in true },
                              play: { _, _ in Issue.record("late playback") })?.value
        }
        #expect(!enabled)
    }

    @Test func eachHoverUsesTheDisplayedRevisionAndOnlyOneCardPlays() async {
        let first = NoodletHover(), second = NoodletHover()
        var events: [String] = []
        func card(_ revision: String) -> NoodletCardPreview {
            NoodletCardPreview(title: "Game", image: Data(), revision: revision, current: { true }, clip: {
                events.append("clip " + $0)
                return clip
            })
        }
        func display(_ item: NoodletCardPreview) -> Bool { events.append("show " + (item.revision ?? "?")); return true }
        for revision in ["1", "2"] {
            await first.enter(delay: .zero, animations: { true }, load: { card(revision) }, display: display, play: { url, current in
                #expect(url == clip && current())
                events.append("play")
                _ = second.enter(animations: { true }, load: { nil }, display: display, play: { _, _ in })
                #expect(!current())
                second.leave()
            })?.value
        }
        #expect(events == ["show 1", "clip 1", "play", "show 2", "clip 2", "play"])
    }
}
