// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
import SwiftUI
#if os(macOS)
import AppKit
import Surface
#endif
@testable import NoodletRuntime
import Testing

@MainActor struct PlayTests {
    private func title(_ id: String, _ name: String, category: String = "games", day: Int? = nil) -> PlayTitle {
        PlayTitle(id: id, name: name, category: category, opened: day.map { Date(timeIntervalSince1970: Double($0)) },
                  picture: { nil }, clip: { nil })
    }

    @Test func controllerNoteOnlyShowsOnAnUnsupportedGameWhileSelectedOrHovered() {
        #expect(!ControllerNote.isVisible(unsupported: true, selected: false, hovered: false))
        #expect(ControllerNote.isVisible(unsupported: true, selected: true, hovered: false))
        #expect(ControllerNote.isVisible(unsupported: true, selected: false, hovered: true))
        #expect(!ControllerNote.isVisible(unsupported: false, selected: true, hovered: true))
    }

    @Test func hintClockStartsAfterTheIntroAndSurvivesRotationAndKeys() {
        let board = PlayBoard()
        board.update([title("a", "A"), title("b", "B")])
        let now = ContinuousClock.now
        #expect(board.hints.start(afterIntro: board.intro.finished, now: now) == nil)
        board.intro.skip()
        let deadline = board.hints.start(afterIntro: board.intro.finished, now: now)
        #expect(deadline == now.advanced(by: .seconds(4)))
        board.move(.right)
        #expect(board.hints.start(afterIntro: true, now: now.advanced(by: .seconds(2))) == deadline)
        board.hints.dismiss(keepingPointer: true)
        board.move(.left)
        #expect(!board.showsHints(voiceOver: false))
        #expect(board.hints.start(afterIntro: true, now: now.advanced(by: .seconds(8))) == nil)
    }

    @Test func connectedPadHidesHintsImmediatelyButTheTVLayoutAloneDoesNot() {
        let board = PlayBoard()
        board.controller = true
        board.update([title("a", "A")])
        #expect(board.showsHints(voiceOver: false))
        #expect(!board.hints.visible(controller: true, instructions: false, voiceOver: false))
        board.hints.dismiss()
        #expect(!board.showsHints(voiceOver: false))
        #expect(board.showsHints(voiceOver: true))
        #expect(board.hints.visible(controller: true, instructions: false, voiceOver: true))
    }

    @Test func emptyAndErrorScreensKeepInstructionsEvenAfterTheHintsFade() {
        let board = PlayBoard()
        board.hints.dismiss()
        board.update([])
        #expect(board.showsHints(voiceOver: false))
        board.update([title("a", "A")])
        board.problem = "Offline"
        #expect(board.showsHints(voiceOver: false))
        #expect(board.hints.visible(controller: true, instructions: board.needsInstructions, voiceOver: false))
        board.move(.choose)
        #expect(!board.showsHints(voiceOver: false))
    }

    @Test func bottomEdgeRevealsExitUntilPointerLeavesTheFooter() {
        let board = PlayBoard()
        board.update([title("a", "A")])
        board.hints.hover(distanceFromBottom: 1, scale: 1)
        board.hints.dismiss(keepingPointer: true)
        #expect(board.showsHints(voiceOver: false))
        board.hints.hover(distanceFromBottom: 50, scale: 1)
        #expect(board.showsHints(voiceOver: false))
        board.hints.hover(distanceFromBottom: 120, scale: 1)
        #expect(!board.showsHints(voiceOver: false))
        board.hints.hover(distanceFromBottom: 2, scale: 1)
        #expect(board.showsHints(voiceOver: false))
        board.leaveShelves()
        #expect(!board.showsHints(voiceOver: false))
    }

    @Test func returningFromAGameNeverRestartsHintsButOpeningPlayAgainDoes() {
        let board = PlayBoard()
        board.update([title("a", "A")])
        board.leaveShelves()
        board.update([title("a", "A")])
        #expect(!board.showsHints(voiceOver: false))
        #expect(board.hints.start(afterIntro: true, now: .now) == nil)
        let reopened = PlayBoard()
        reopened.update([title("a", "A")])
        #expect(reopened.showsHints(voiceOver: false))
    }

    @Test func controllerReachesBothTabsAndRestoresTheExactTitleAfterItMoves() {
        let board = PlayBoard()
        let entries = [title("mac", "Orbit"), title("hub", "Orbit", day: 2),
                       title("tool", "Clock", category: "utilities", day: 4), title("new", "Coast", day: 2)]
        board.update(entries)
        #expect(board.items.map(\.id) == ["new", "hub", "mac"])
        var opened: String?
        board.activate = { opened = $0.id }
        board.move(.right)
        board.move(.up)
        #expect(board.onTabs)
        board.move(.right)
        board.move(.down)
        board.move(.choose)
        #expect(opened == "tool")
        board.move(.up)
        board.move(.left)
        board.move(.choose)
        board.move(.choose)
        #expect(opened == "hub")
        board.current?.still = Image(systemName: "moon")
        board.update([title("hub", "Orbit", day: 5)] + entries.filter { $0.id != "hub" })
        #expect(board.current?.id == "hub" && board.index == 0)
        #expect(board.current?.still != nil)
    }

    @Test func shouldersRestoreEachCategoryFromTheGridAndTabsWithoutWrapping() {
        let board = PlayBoard()
        let games = (1...8).map { title("\($0)", "Game \($0)") }
        board.update(games)
        board.focus("8")
        board.move(.rightShoulder)
        #expect(board.current?.id == "8")
        board.update(games + [title("a", "A", category: "media"), title("b", "B", category: "media")])
        board.move(.leftShoulder)
        #expect(board.current?.id == "8")
        board.move(.rightShoulder)
        board.move(.right)
        board.move(.rightShoulder)
        #expect(board.current?.id == "b" && !board.onTabs)
        board.move(.up)
        board.move(.leftShoulder)
        #expect(board.onTabs && board.current?.id == "8")
        board.move(.down)
        board.move(.rightShoulder)
        #expect(board.current?.id == "b" && !board.onTabs)
    }

    @Test func tabsComeAndGoWhileTheSameTitleStaysSelected() {
        let board = PlayBoard()
        let player = title("radio", "Radio", category: "media")
        let game = title("orbit", "Orbit")
        let sketch = title("draw", "Sketch", category: "creativity")
        board.update([game])
        #expect(board.tabs.isEmpty && board.current?.id == "orbit")
        board.update([player, game])
        #expect(board.tabs == ["games", "media"])
        board.update([sketch, player, game])
        #expect(board.tabs == ["games", "media", "creativity"])
        board.move(.up)
        board.move(.right)
        board.move(.right)
        board.move(.right)
        #expect(board.onTabs && board.current?.id == "draw")
        board.update([sketch])
        #expect(board.tabs.isEmpty && !board.onTabs && board.current?.id == "draw")
        board.update([game, player, title("draw", "Sketch", category: "writing")])
        #expect(board.category == "writing" && board.current?.id == "draw")
        board.update([game, player])
        #expect(board.category == "games" && board.current?.id == "orbit")
    }

    @Test func portraitMakesRoomForMoreRowsAndRotationKeepsTheChosenGame() {
        let tablet = PlayScreen.Layout(size: CGSize(width: 834, height: 1194), display: .tablet)
        let landscape = PlayScreen.Layout(size: CGSize(width: 1194, height: 834), display: .tablet)
        #expect(tablet.portrait && tablet.columns == 2 && tablet.width > 340)
        #expect(!landscape.portrait && landscape.columns == 3)
        #expect(PlayScreen.Layout(size: CGSize(width: 3440, height: 1440), display: .television).columns == 4)
        let board = PlayBoard()
        board.update((1...40).map { title("\($0)", "Game \($0)") } + [title("other", "Notes", category: "utilities")])
        board.focus("other")
        #expect(board.category == "utilities")
        board.focus("31")
        board.columns = tablet.columns
        board.move(.down)
        #expect(board.current?.id == "33")
        board.columns = landscape.columns
        #expect(board.current?.id == "33")
        board.move(.down)
        #expect(board.current?.id == "36")
    }

    @Test func tapSelectsBeforePlayingOnTabletAndOpensImmediatelyOnMac() {
        let board = PlayBoard()
        let first = title("a", "A"), second = title("b", "B")
        board.update([first, second])
        board.controller = true
        var launched: [String] = []
        board.activate = { launched.append($0.id) }
        board.tap(second, tablet: true)
        #expect(!board.controller && board.current?.id == "b" && launched.isEmpty)
        board.tap(second, tablet: true)
        board.tap(first, tablet: false)
        #expect(launched == ["b", "a"])
    }

    @Test func fortyTitlesEndWithOneBoxAndNoWrap() {
        let board = PlayBoard()
        board.update((1...40).map { title("\($0)", "Game \($0)") })
        board.move(.right)
        board.move(.right)
        board.move(.right)
        #expect(board.index == 2)
        for _ in 0..<14 { board.move(.down) }
        #expect(board.index == 39)
        board.move(.right)
        board.move(.left)
        #expect(board.index == 39)
        board.move(.up)
        #expect(board.index == 36)
    }

    @Test func noGamesAndAnEmptyLibraryNeedNoPointer() {
        let board = PlayBoard()
        var exits = 0, libraries = 0
        board.exit = { exits += 1 }
        board.openLibrary = { libraries += 1 }
        board.update([title("map", "Map", category: "utilities")])
        board.move(.up)
        #expect(!board.onTabs && board.current?.id == "map")
        board.update([])
        board.move(.down)
        board.move(.choose)
        board.move(.back)
        #expect(exits == 1 && libraries == 1)
    }

    #if os(macOS)
    @Test func introUsesOneClockAndReduceMotionSkipsBeforeDrawing() {
        let board = PlayBoard()
        let now = Date()
        board.intro.begin(at: now, reduceMotion: false)
        board.intro.begin(at: now.addingTimeInterval(1), reduceMotion: false)
        #expect(board.intro.started == now && !board.intro.finished)
        #expect(PlayIntro.duration == 2.25)
        board.pad.onOtherMenuButton?()
        #expect(board.intro.finished && !board.intro.skip())
        let next = PlayBoard()
        next.intro.begin(at: now, reduceMotion: true)
        next.intro.begin(at: now, reduceMotion: false)
        #expect(next.intro.started == nil && next.intro.finished)
    }

    @Test func introConsumesTheFirstKeyOrClickAndEscapeClosesInstead() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { return }
        for key: UInt16 in [0, 36, 53, 123, 999] {
            let game = title("1", "Game")
            let window = PlayWindow(screen: screen, local: false, load: { [game] }, launch: { _, _, _ in })
            defer { window.close() }
            window.board.update([game])
            let event = key == 999
                ? NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                : NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: key)
            window.sendEvent(try #require(event))
            #expect(window.playing == nil)
            if key == 53 { #expect(window.contentView == nil) }
            else { #expect(window.board.intro.finished) }
        }
    }

    @Test func keysAndGamepadUseTheSameMoves() {
        #expect(PlayWindow.input(123) == .left)
        #expect(PlayWindow.input(124) == .right)
        #expect(PlayWindow.input(125) == .down)
        #expect(PlayWindow.input(126) == .up)
        #expect(PlayWindow.input(36) == .choose)
        #expect(PlayWindow.input(76) == .choose)
        #expect(PlayWindow.input(53) == .back)
        #expect(PlayWindow.input(0) == nil)
    }

    @Test func hubGameReceivesOnlyShortEscapeWhenItUsesTheMenu() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { return }
        let game = title("1", "Game")
        let window = PlayWindow(screen: screen, local: false, load: { [game] }, launch: { _, _, _ in })
        defer { window.close() }
        window.board.update([game])
        window.start(game)
        let id = try #require(window.playing)
        let pad = HardwareGamepad()
        var keys: [GamepadKeyChange] = []
        pad.attach(Gamepad(menu: "escape")) { keys.append($0) }
        defer { pad.detach() }
        pad.onView = { [weak window] in window?.finish(id) }
        window.gamePad = pad
        func escape(_ type: NSEvent.EventType, at time: TimeInterval) throws {
            window.sendEvent(try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: time, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        }
        try escape(.keyDown, at: 3)
        try escape(.keyUp, at: 3.1)
        #expect(keys.map(\.pressed) == [true, false] && window.playing == id)
        try escape(.keyDown, at: 4)
        try escape(.keyUp, at: 5.2)
        #expect(keys.count == 2 && window.playing == nil)
    }

    @Test func escapeAndTheBackButtonsCancelAnUnansweredLaunch() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { return }
        let game = title("1", "Game")
        let window = PlayWindow(screen: screen, local: false, load: { [game] }, launch: { _, _, _ in
            try await Task.sleep(for: .seconds(60))
        })
        defer { window.close() }
        window.board.update([game])
        window.start(game)
        let first = try #require(window.playing)
        window.waitForApplet(first)
        window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        #expect(window.playing == nil && window.board.current?.id == game.id)
        window.start(game)
        window.board.pad.menu?(.back)
        #expect(window.playing == nil && window.board.current?.id == game.id)
    }

    @Test func appletExitAndFailedGameRestoreTheGridButAnOldCloseDoesNot() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { return }
        let game = title("1", "Game")
        let window = PlayWindow(screen: screen, local: true, load: { [game] }, launch: { _, _, _ in })
        defer { window.close() }
        window.board.update([game])
        window.start(game)
        let id = try #require(window.playing)
        window.finish(UUID())
        #expect(window.playing == id)
        window.watch(nil, for: id)
        #expect(window.playing == nil)
        window.start(game)
        let next = try #require(window.playing)
        window.finish(id)
        #expect(window.playing == next)
        window.finish(next, problem: "Ended")
        #expect(window.board.problem == "Ended" && window.board.intro.finished)
        window.board.move(.choose)
        #expect(window.board.problem == nil && window.board.current?.id == game.id)
    }
    #endif

    @Test func hintsMatchTheController() {
        let xbox = PlayButtons(category: GCProductCategoryXboxOne, hasView: true)
        #expect(xbox.choose == "A" && xbox.leave == "View" && xbox.exit == "Menu")
        let ps = PlayButtons(category: GCProductCategoryDualSense, hasView: true)
        #expect(ps.choose == "✕" && ps.leave == "Create" && ps.exit == "Options")
        #expect(PlayButtons(category: GCProductCategoryDualShock4, hasView: true).leave == "Share")
        #expect(PlayButtons(category: nil, hasView: false).leave == "Hold Menu")
    }
}

#if os(macOS)
import XCTest

@MainActor final class ForegroundPlayTests: XCTestCase {
    func testCloseReturnsTheSameTileToTheForegroundWithKeyboardFocus() async throws {
        let app = NSApplication.shared
        guard let screen = NSScreen.main else { return }
        let policy = app.activationPolicy()
        defer { app.setActivationPolicy(policy) }
        app.setActivationPolicy(.regular)
        func title(_ id: String, _ name: String) -> PlayTitle {
            PlayTitle(id: id, name: name, category: "games", opened: nil, picture: { nil }, clip: { nil })
        }
        let first = title("1", "Dunes"), game = title("2", "Orbit Hop")
        // While playing, another title arrives before this one and a second category appears.
        let newGame = title("3", "Comet")
        let radio = PlayTitle(id: "4", name: "Radio", category: "media", opened: nil, picture: { nil }, clip: { nil })
        let window = PlayWindow(screen: screen, local: false, load: { [newGame, first, game, radio] }, launch: { _, _, _ in })
        defer { window.close() }
        window.board.update([first, game])
        window.makeKeyAndOrderFront(nil)
        window.board.move(.right)
        window.board.move(.choose)
        let id = try XCTUnwrap(window.playing)
        window.waitForApplet(id)
        XCTAssertTrue(window.isVisible && !window.hidesOnDeactivate)
        XCTAssertEqual(window.frame, screen.frame)
        let other = NSWindow(contentRect: .init(x: 50, y: 50, width: 200, height: 100),
                             styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil)
        other.close()
        DistributedNotificationCenter.default().postNotificationName(
            PlayWindow.gameEnded, object: id.uuidString, userInfo: nil, deliverImmediately: true)
        // XCTest drives the run loop without dispatching AppKit’s activation events.
        let end = ContinuousClock.now.advanced(by: .seconds(3))
        while (window.playing != nil || !app.isActive || !window.isKeyWindow), ContinuousClock.now < end {
            while let event = app.nextEvent(matching: [.appKitDefined, .applicationDefined], until: .distantPast, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(window.playing == nil)
        XCTAssertTrue(app.isActive)
        XCTAssertTrue(NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier)
        XCTAssertTrue(app.keyWindow === window && window.isVisible)
        XCTAssertEqual(window.board.tabs, ["games", "media"])
        XCTAssertEqual(window.board.index, 2)
        XCTAssertTrue(window.board.current?.id == game.id)
        XCTAssertEqual(window.frame, screen.frame)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: app.keyWindow?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 123))
        app.sendEvent(key)
        XCTAssertTrue(window.board.current?.id == first.id)
    }
}
#endif
