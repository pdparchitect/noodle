// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodletRuntime
import SwiftUI
import UIKit
import Testing
@testable import NoodleMobile

@MainActor struct FloatingPlayerTests {
    @Test func staysBetweenCallAndComposer() {
        for size in [CGSize(width: 375, height: 647), CGSize(width: 852, height: 372), CGSize(width: 1024, height: 1340)] {
            for height: CGFloat in [0, 52, 135, 380, 800] {
                let area = CGRect(x: 0, y: 96, width: size.width, height: height)
                for x: CGFloat in [-600, 0, 600] {
                    for y: CGFloat in [-900, 0, 900] {
                        let corner = FloatingCorner(nearest: CGPoint(x: x, y: y), in: area)
                        let frame = corner.frame(for: size, in: area, drag: CGSize(width: x, height: y))
                        #expect(frame == .zero || area.contains(frame))
                        #expect(frame == .zero || (frame.width >= 88 && frame.height >= 44))
                    }
                }
            }
        }
    }

    @Test func pausesGamesUnlessOverridden() throws {
        var manifest = NoodletManifest(title: "Player")
        #expect(!manifest.pausesWhenSmall)
        manifest.category = "games"
        #expect(manifest.pausesWhenSmall)
        manifest.minimized = .play
        let copy = try JSONDecoder().decode(NoodletManifest.self, from: JSONEncoder().encode(manifest))
        #expect(!copy.pausesWhenSmall)
        manifest.category = "media"
        manifest.minimized = .pause
        #expect(manifest.pausesWhenSmall)
    }
}

extension FloatingPlayerTests {
    /// Done leads back to Library, but not once the person went on to something else meanwhile.
    @Test func doneLeadsBackToWhereTheNoodletWasOpened() {
        func item() -> LiveItem {
            LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Game", symbol: "gamecontroller")
        }
        let player = FloatingPlayer(), hub = NSObject()
        var returns = 0
        func open(_ item: LiveItem) { player.open(hub, item, back: { returns += 1 }) { Text("Game") } }

        open(item())
        player.close()
        #expect(returns == 1 && player.active == nil)
        player.close()
        #expect(returns == 1)

        open(item())
        player.minimize()
        player.restore()
        player.close()
        #expect(returns == 1, "Minimized, the chats were in front")

        open(item())
        player.open(hub, item()) { Text("Another") }
        player.replace()
        #expect(returns == 1, "Another page took its place")
        player.close()
        #expect(returns == 1, "And came from elsewhere")

        open(item())
        player.keepJoined([])
        #expect(returns == 1 && player.active == nil, "Its Hub is gone")
    }

    @Test func reopeningTheSameStreamStopsSystemPictureBeforeRestoring() {
        let player = FloatingPlayer()
        let hub = NSObject()
        let item = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Game", symbol: "gamecontroller")
        player.open(hub, item) { Text("Game") }
        let id = player.active?.id
        player.minimize()
        var stops = 0
        player.stopSystemPicture = {
            #expect(player.small)
            stops += 1
        }
        #expect(!player.visible && !player.coversChat && !player.canMinimize)
        player.open(hub, item) { Text("Game") }
        #expect(stops == 1 && player.active?.id == id && player.pending == nil)
        #expect(player.visible && player.coversChat && player.canMinimize)
        player.open(hub, item) { Text("Game") }
        #expect(stops == 1)
    }

    @Test func invisiblePlayerNeverCoversChatDuringSystemRestore() {
        let player = FloatingPlayer()
        let item = LiveItem(source: .own(.computer(UUID())), kind: .computer, title: "Mac", symbol: "desktopcomputer")
        player.open(nil, item) { Text("Mac") }
        player.minimize()
        player.stopSystemPicture = {}
        player.restore() // The system may ask to restore before reporting that PiP stopped.
        #expect(!player.small && !player.visible && !player.coversChat && !player.canMinimize)
        player.stopSystemPicture = nil
        #expect(player.visible && player.coversChat)
        player.separate = true
        #expect(!player.visible && !player.coversChat)
        player.close()
        #expect(!player.visible && !player.coversChat)
    }

    @Test func returnTabStaysInTheWindowWhenKeyboardAndDraftFillChat() {
        for size in [CGSize(width: 852, height: 150), CGSize(width: 375, height: 400),
                     CGSize(width: 100, height: 200), CGSize(width: 32, height: 24)] {
            for area in [CGRect.zero, CGRect(x: 0, y: 60, width: size.width, height: 52),
                         CGRect(x: 0, y: size.height + 8, width: size.width, height: 0)] {
                for left in [true, false] {
                    let corner = FloatingCorner(left: left)
                    let picture = corner.frame(for: size, in: area, typing: true)
                    #expect(picture.isEmpty)
                    let tab = corner.tabFrame(for: picture, in: area, size: size)
                    #expect(CGRect(origin: .zero, size: size).contains(tab))
                    #expect(tab.width == min(44, size.width) && tab.height == min(44, size.height))
                    #expect(left ? tab.minX == 0 : tab.maxX == size.width)
                }
            }
        }
    }
}

extension FloatingPlayerTests {
    @Test func onlyTheSmallPictureClipsOverflow() throws {
        for small in [true, false] {
            let size = CGSize(width: 160, height: 160)
            let stage = FloatingStage(size: size, area: CGRect(origin: .zero, size: size),
                                      small: small, title: "Page", restore: {}, close: {}) {
                Color.red.frame(width: 240, height: 240)
            }.frame(width: 160, height: 160).padding(20).background(Color.blue)
            let image = try #require(ImageRenderer(content: stage).cgImage)
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: -145, y: -190, width: 200, height: 200))
            let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            #expect((pixel[0] > pixel[2]) == !small)
        }
    }

    @Test func keyboardAndTucking() {
        let size = CGSize(width: 375, height: 647)
        let area = CGRect(origin: .zero, size: size)
        let corner = FloatingCorner()
        let normal = corner.frame(for: size, in: area)
        let typing = corner.frame(for: size, in: area, typing: true)
        let ratio = typing.width * typing.height / (normal.width * normal.height)
        #expect((0.48...0.52).contains(ratio))
        #expect(corner.released(from: normal, by: CGSize(width: 140, height: 0), in: area).tucked)
        let wide = corner.frame(for: CGSize(width: 1920, height: 1080), in: area)
        #expect(abs(wide.width / wide.height - 16.0 / 9) < 0.02)
    }

    @Test func callAndLostPageKeepTheSession() {
        let player = FloatingPlayer()
        let item = LiveItem(source: .card(conversationID: UUID(), attachmentID: UUID()),
                            kind: .noodlet, title: "Music", symbol: "music.note")
        let hub = NSObject()
        player.open(hub, item) { Text("Music") }
        let id = player.active?.id
        let page = UIView()
        player.page = page
        player.onTV = true
        player.minimize()
        #expect(!player.small)
        player.onTV = false
        player.call = true
        #expect(player.small && player.page === page && player.active?.id == id)
        let music = NoodletManifest(title: "Music")
        #expect(Playback(small: player.small, call: player.call, ready: true).mutes(music))
        player.call = false
        #expect(!Playback(small: player.small, call: player.call, ready: true).mutes(music))
        player.pageStopped()
        #expect(player.page == nil && !player.small && player.active?.id == id)
    }

    @Test func onePlayerUntilConfirmedOrHubLeft() {
        let player = FloatingPlayer()
        let hub = NSObject()
        let first = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Game", symbol: "gamecontroller")
        let next = LiveItem(source: .own(.computer(UUID())), kind: .computer, title: "Linux", symbol: "desktopcomputer")
        player.open(hub, first) { Text("Game") }
        let id = player.active?.id
        player.minimize()
        player.open(hub, next) { Text("Linux") }
        #expect(player.small && player.active?.id == id && player.pending != nil)
        player.pending = nil
        player.open(hub, first) { Text("Game") }
        #expect(!player.small && player.active?.id == id)
        player.minimize()
        player.open(hub, next) { Text("Linux") }
        let previous = player.active!.id
        player.mounted(previous)
        player.replace()
        #expect(player.active == nil && player.pending == nil)
        player.ended(UUID())
        #expect(player.active == nil)
        player.ended(previous)
        player.onTV = true
        player.ended(previous)
        #expect(player.onTV && !player.owns(previous))
        #expect(player.active?.source == next.source && player.pending == nil && !player.small)
        player.keepJoined([])
        #expect(player.active == nil)
    }
}

extension FloatingPlayerTests {
    @Test func onlyDeliberateDownwardSwipesMinimize() {
        #expect(PlayerSwipe.minimizes(CGSize(width: 0, height: 64)))
        #expect(PlayerSwipe.minimizes(CGSize(width: -25, height: 100)))
        #expect(!PlayerSwipe.minimizes(CGSize(width: 0, height: 32)))
        #expect(!PlayerSwipe.minimizes(CGSize(width: 0, height: -120)))
        #expect(!PlayerSwipe.minimizes(CGSize(width: 100, height: 75)))
        #expect(!PlayerSwipe.minimizes(CGSize(width: -100, height: 75)))
    }

    @Test func onlyTouchesInTheNavigationBarReachItsPan() {
        let root = UIView()
        let bar = UINavigationBar()
        let done = UIButton()
        let page = UIScrollView()
        root.addSubview(bar)
        root.addSubview(page)
        bar.addSubview(done)
        #expect(PlayerSwipe.inNavigationBar(bar))
        #expect(PlayerSwipe.inNavigationBar(done))
        #expect(!PlayerSwipe.inNavigationBar(page))
        #expect(!PlayerSwipe.inNavigationBar(root))
        #expect(!PlayerSwipe.inNavigationBar(nil))
    }

    @Test func onlyActiveFullScreenContentOffersMinimize() {
        let player = FloatingPlayer()
        #expect(!player.canMinimize)
        player.open(nil, nil) { Text("Play") }
        #expect(!player.canMinimize)
        let item = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Game", symbol: "gamecontroller")
        player.changed(to: item, on: nil)
        #expect(player.canMinimize)
        for state in [\FloatingPlayer.separate, \FloatingPlayer.onTV] {
            player[keyPath: state] = true
            #expect(!player.canMinimize)
            player.minimize()
            #expect(!player.small)
            player[keyPath: state] = false
        }
        player.minimize()
        #expect(player.small && !player.canMinimize)
        player.restore()
        #expect(player.canMinimize)
        player.changed(to: nil, on: nil)
        #expect(!player.canMinimize)
    }
}

extension FloatingPlayerTests {
    @Test func gameControlsShareOneRowWithOnlyLandscapeClearance() {
        let player = FloatingPlayer()
        player.open(nil, nil) { Text("Play") }
        let item = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Game", symbol: "gamecontroller")
        player.changed(to: item, on: nil)
        let bar = NoodletPlayerBar(mode: .constant(.over), close: {}, title: "Game", options: [NoodletOption("Play on TV", "tv") {}])
        .environment(\.floatingPlayer, player)
        .dynamicTypeSize(.large)

        for width: CGFloat in [320, 390, 568, 750] {
            let upright = width < 500
            let host = UIHostingController(rootView: bar.environment(\.verticalSizeClass, upright ? .regular : .compact))
            host.safeAreaRegions = []
            let size = host.sizeThatFits(in: CGSize(width: width, height: 200))
            #expect(size.height == (upright ? 44 : 48))
            #expect(size.width <= width)
            #expect(size.width >= 3 * 44)
        }
    }
}

extension FloatingPlayerTests {
    @Test func connectedControllersRemoveOnlyTheTouchControlsOption() {
        func labels(_ connected: Bool, tv: Bool = false) -> [String] {
            NoodletOption.play(hasControls: true, controller: connected, controls: .constant(true), onTV: tv,
                               available: true, onPhone: .constant(false), connecting: .constant(false)).map(\.title)
        }
        #expect(labels(false).first == "Hide Controls")
        #expect(labels(true) == Array(labels(false).dropFirst()))
        #expect(!labels(false, tv: true).contains("Hide Controls"))
    }

    @Test func buttonSettingsUseStableValues() {
        #expect(NoodletButtons.allCases.map(\.rawValue) == ["above", "over", "hidden"])
        #expect(NoodletButtons.allCases.map(\.title) == ["Above the Page", "Over the Page", "Hidden"])
        #expect(NoodletButtons.stripChoices.map(\.stripTitle) == ["Show Buttons", "Hide Buttons"])
        #expect(NoodletButtons.allCases.map(\.stripMode) == [.over, .over, .hidden])
        #expect(NoodletButtons.stripChoices.map(\.stripMode) == NoodletButtons.stripChoices)
    }

    @Test func noodletsAlwaysHaveAnExit() {
        var state = NoodletBarVisibility(mode: .hidden, playing: true, onTV: false,
                                      voiceOver: false, switchControl: false, keyboard: false,
                                      size: CGSize(width: 734, height: 372))
        func check(_ expected: NoodletBarVisibility.Phase, after: Duration = .seconds(60), learned: Bool = true) {
            let phase = state.phase(after: after, learned: learned)
            #expect(phase == expected)
            #expect(phase.showsBar != phase.showsHandle)
        }
        check(.visible, after: .milliseconds(2999))
        check(.hint, after: .seconds(3), learned: false)
        check(.hint, learned: false)
        check(.handle)
        check(.visible, after: .zero)
        state.mode = .over
        check(.visible)
        state.mode = .above
        check(.visible)
        state.mode = .hidden
        // Losing readiness includes loading, a call, the game menu, a stalled page or an error.
        for flag in [\NoodletBarVisibility.playing, \.onTV, \.menuOpen, \.voiceOver, \.switchControl, \.keyboard] {
            state[keyPath: flag].toggle()
            check(.visible)
            state[keyPath: flag].toggle()
            check(.visible, after: .zero)
            check(.handle)
        }
        state.size = .zero
        check(.visible)
        state.size = CGSize(width: 393, height: 759)
        check(.visible, after: .zero)
        check(.handle)
    }
}
