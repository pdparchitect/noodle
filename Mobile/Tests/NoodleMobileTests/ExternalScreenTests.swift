// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
import HubLink
import NoodletRuntime
import Surface
import UIKit
import WebKit
import XCTest

@testable import NoodleMobile

/// A TV reached by Screen Mirroring or a cable shows the game while the phone becomes its controller.
@MainActor final class ExternalScreenTests: XCTestCase {
    /// Only a game goes to the TV: one with controls, while iOS has a TV for it, unless brought back to the phone.
    func testAGameGoesToTheTVWhileOneIsAvailable() {
        let game = Gamepad(buttons: [Gamepad.Button(key: "space")])
        XCTAssertFalse(ExternalScreen.plays(game, available: false, onPhone: false))
        XCTAssertTrue(ExternalScreen.plays(game, available: true, onPhone: false))
        XCTAssertFalse(ExternalScreen.plays(game, available: true, onPhone: true))
        XCTAssertFalse(ExternalScreen.plays(nil, available: true, onPhone: false))
    }

    /// A page is one view, so the screen that shows it last holds it, and the one it left
    /// going away does not take it along.
    func testAPageMovedToTheTVStaysWhenThePhoneLetsGo() {
        let page = UIView()
        let phone = MovableView.Holder(), tv = MovableView.Holder()
        let phoneWindow = UIView()
        phoneWindow.addSubview(phone)
        phone.hold(page)
        XCTAssertTrue(page.superview === phone)

        tv.hold(page)
        phone.removeFromSuperview()
        XCTAssertTrue(page.superview === tv)
        tv.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        tv.layoutIfNeeded()
        XCTAssertEqual(page.frame, tv.bounds)
    }
}

/// While the TV shows the game and a controller covers every button, the phone lists the controllers.
@MainActor final class ConnectedControllerTests: XCTestCase {
    func testAControllerIsShownByItsMakersLogo() {
        XCTAssertEqual(ConnectedController.symbol(for: GCProductCategoryXboxOne), "logo.xbox")
        XCTAssertEqual(ConnectedController.symbol(for: GCProductCategoryDualSense), "logo.playstation")
        XCTAssertEqual(ConnectedController.symbol(for: GCProductCategoryDualShock4), "logo.playstation")
        XCTAssertEqual(ConnectedController.symbol(for: "Switch Pro Controller"), "gamecontroller.fill")
    }

    func testABatteryShowsAsTheNearestQuarter() {
        XCTAssertEqual(ConnectedController.batterySymbol(level: 0.9, charging: false), "battery.100percent")
        XCTAssertEqual(ConnectedController.batterySymbol(level: 0.6, charging: false), "battery.50percent")
        XCTAssertEqual(ConnectedController.batterySymbol(level: 0.05, charging: false), "battery.0percent")
        XCTAssertEqual(ConnectedController.batterySymbol(level: 0.4, charging: true), "battery.100percent.bolt")
    }

    func testOnlyGameControllersAreListed() {
        let pad = GCController.withExtendedGamepad()
        let listed = ConnectedController.list([pad])
        XCTAssertEqual(listed.count, 1)
        XCTAssertFalse(listed[0].name.isEmpty)
        XCTAssertTrue(ConnectedController.list([GCController.withMicroGamepad()]).isEmpty)
    }
}

/// The controller's View button shows the conversation's noodlets over a game on the TV.
@MainActor final class NoodletMenuTests: XCTestCase {
    private func noodlet(_ name: String) -> LiveItem {
        LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: name, symbol: "square.grid.2x2")
    }

    func testTheMenuMovesAlongTheNoodletsThenCloseGame() {
        let first = noodlet("Racer"), second = noodlet("Tetris")
        let menu = NoodletMenu(choices: [first, second], current: first.id)
        XCTAssertEqual(menu.items.count, 3)
        XCTAssertEqual(menu.start, 0)
        XCTAssertEqual(menu.respond(to: .right, at: 0), .move(1))
        XCTAssertEqual(menu.respond(to: .right, at: 2), .move(2))
        XCTAssertEqual(menu.respond(to: .left, at: 0), .move(0))
    }

    func testChoosingSwitchesGamesResumesOrCloses() {
        let first = noodlet("Racer"), second = noodlet("Tetris")
        let menu = NoodletMenu(choices: [first, second], current: first.id)
        XCTAssertEqual(menu.respond(to: .choose, at: 0), .resume)
        XCTAssertEqual(menu.respond(to: .choose, at: 1), .open(second))
        XCTAssertEqual(menu.respond(to: .choose, at: 2), .closeGame)
        XCTAssertEqual(menu.respond(to: .back, at: 1), .resume)
    }
}

/// The View button opens the menu over any noodlet, on the TV or on the phone.
@MainActor final class GameMenuTests: XCTestCase {
    private func playMenu(_ count: Int) -> NoodleMobile.NoodletMenu {
        let games = (0..<count).map { LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Game \($0)", symbol: "gamecontroller") }
        return NoodletMenu(choices: games, current: games.last?.id, fromPlay: true)
    }

    func testPhoneSteersTVMenuWithoutAConnectedController() {
        let hardware = HardwareGamepad(), menu = GameMenu()
        var exits = 0
        func press(_ key: String) { menu.phoneKey(.init(key: key, pressed: true)) }
        menu.present(playMenu(3), hardware: hardware) { exits += 1 }
        press("left")
        menu.phoneKey(.init(key: "left", pressed: false))
        XCTAssertEqual(menu.selected, 1)
        press("up")
        XCTAssertTrue(menu.homeFocused)
        press("down")
        press("right")
        press("enter")
        XCTAssertNil(menu.selected)
        XCTAssertEqual(exits, 0)
        menu.present(playMenu(3), hardware: hardware) { exits += 1 }
        press("escape")
        XCTAssertNil(menu.selected)
        XCTAssertEqual(exits, 0)
        menu.present(playMenu(3), hardware: hardware) { exits += 1 }
        press("up")
        press("enter")
        XCTAssertEqual(exits, 1)
        XCTAssertNil(hardware.menu)
    }

    func testPlayHomeIsTwoPressesAwayWithOneOrTwentyGames() {
        for count in [1, 20] {
            let hardware = HardwareGamepad(), gameMenu = GameMenu(), menu = playMenu(count)
            var closed = 0
            XCTAssertEqual(menu.items.count, count)
            gameMenu.present(menu, hardware: hardware) { closed += 1 }
            XCTAssertEqual(gameMenu.selected, count - 1)
            hardware.menu?(.up)
            XCTAssertTrue(gameMenu.homeFocused)
            hardware.menu?(.choose)
            XCTAssertEqual(closed, 1)
            XCTAssertNil(gameMenu.snapshot)
            XCTAssertNil(hardware.menu)
        }
    }

    func testHomeKeepsTheBrowsedCardAndBackResumesWithoutClosing() {
        let hardware = HardwareGamepad(), gameMenu = GameMenu()
        gameMenu.present(playMenu(20), hardware: hardware) { XCTFail("B must resume") }
        hardware.menu?(.right)
        XCTAssertEqual(gameMenu.selected, 19)
        hardware.menu?(.left)
        hardware.menu?(.up)
        hardware.menu?(.right)
        hardware.menu?(.down)
        XCTAssertFalse(gameMenu.homeFocused)
        XCTAssertEqual(gameMenu.selected, 18)
        hardware.menu?(.up)
        hardware.menu?(.back)
        XCTAssertNil(gameMenu.selected)
        XCTAssertFalse(gameMenu.homeFocused)
    }

    func testTappingHomeAndTappingCurrentCardWhileHomeHasFocus() {
        let hardware = HardwareGamepad(), gameMenu = GameMenu()
        var closed = 0
        gameMenu.present(playMenu(1), hardware: hardware) { closed += 1 }
        hardware.menu?(.up)
        gameMenu.activate(0)
        XCTAssertEqual(closed, 0)
        XCTAssertNil(gameMenu.snapshot)
        gameMenu.present(playMenu(1), hardware: hardware) { closed += 1 }
        gameMenu.home()
        XCTAssertEqual(closed, 1)
        XCTAssertNil(gameMenu.snapshot)
    }

    func testHomeIsStillReachableIfAllTitlesDisappear() {
        let hardware = HardwareGamepad(), gameMenu = GameMenu()
        var closed = 0
        gameMenu.present(playMenu(0), hardware: hardware) { closed += 1 }
        hardware.menu?(.down)
        XCTAssertTrue(gameMenu.homeFocused)
        hardware.menu?(.choose)
        XCTAssertEqual(closed, 1)
    }

    func testMenuHoldWithoutViewGoesStraightBackToPlay() {
        let hardware = HardwareGamepad(), gameMenu = GameMenu()
        var closed = 0
        gameMenu.follow(hardware: hardware, menu: { NoodletMenu(fromPlay: true) }, close: { closed += 1 })
        XCTAssertFalse(hardware.hasView)
        hardware.onView?()
        XCTAssertEqual(closed, 1)
        XCTAssertNil(gameMenu.selected)
        XCTAssertNil(hardware.menu)
    }

    func testDisplayedCardAndControllerUseTheSameOrderUntilDismissal() {
        let spy = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Sly Spy", symbol: "gamecontroller")
        let flight = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Sky Flight", symbol: "airplane")
        let hardware = HardwareGamepad(), gameMenu = GameMenu()
        var order = [flight, spy]
        var playing = spy
        gameMenu.follow(hardware: hardware, menu: {
            NoodletMenu(choices: order, current: playing.id) { playing = $0 }
        }, close: {})

        order = [spy, flight]
        hardware.onView?()
        XCTAssertEqual(gameMenu.selected, 0)
        XCTAssertEqual(gameMenu.snapshot?.choices.first, spy)
        order = [flight, spy]
        hardware.menu?(.choose)
        XCTAssertEqual(playing, spy)
        XCTAssertNil(gameMenu.snapshot)

        hardware.onView?()
        XCTAssertEqual(gameMenu.selected, 1)
        XCTAssertEqual(gameMenu.snapshot?.choices.first, flight)
        gameMenu.select(0)
        order = [spy]
        gameMenu.activate(0)
        XCTAssertEqual(playing, flight)
        XCTAssertNil(gameMenu.selected)
    }

    func testTheViewButtonOpensTheMenuWithoutATV() {
        let first = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Racer", symbol: "square.grid.2x2")
        let second = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Tetris", symbol: "square.grid.2x2")
        let menu = NoodletMenu(choices: [first, second], current: first.id)
        let hardware = HardwareGamepad(), gameMenu = GameMenu()
        gameMenu.follow(hardware: hardware, menu: { menu }, close: {})

        hardware.onView?()
        XCTAssertEqual(gameMenu.selected, 0)
        hardware.menu?(.right)
        XCTAssertEqual(gameMenu.selected, 1)
        hardware.menu?(.back)
        XCTAssertNil(gameMenu.selected)
        XCTAssertNil(hardware.menu)
    }
}

/// What the menu shows, and the phone staying awake through a game.
@MainActor final class NoodletPlayerTests: XCTestCase {
    /// Shared links carry no card; the menu shows each one's picture and name once fetched.
    func testTheMenuShowsTheFetchedCards() {
        let bare = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Noodlet", symbol: "square.grid.2x2")
        var fetched = bare
        fetched.title = "Liverpool Street"
        fetched.image = Data([1])
        let other = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: "Other", symbol: "square.grid.2x2")
        let shown = NoodletPlayer.shown([bare, other], fetched: [bare.id: fetched])
        XCTAssertEqual(shown.map(\.title), ["Liverpool Street", "Other"])
    }

    /// Controller presses are not touches, so iOS would dim and lock the phone mid-game; nor is
    /// waiting for a noodlet to download, which locking would stop.
    func testAGameWithAControllerOrOnTheTVOrLoadingKeepsThePhoneAwake() {
        XCTAssertFalse(NoodletPlayer.keepsAwake(onTV: false, controllerConnected: false))
        XCTAssertTrue(NoodletPlayer.keepsAwake(onTV: true, controllerConnected: false))
        XCTAssertTrue(NoodletPlayer.keepsAwake(onTV: false, controllerConnected: true))
        XCTAssertTrue(NoodletPlayer.keepsAwake(onTV: false, controllerConnected: false, loading: true))
    }
}

/// WebKit gives a page controllers only while it is the first responder, which a page on the TV
/// never is, so the phone lends it the controllers in hand as Gamepad API pads.
@MainActor final class LentGamepadTests: XCTestCase {
    /// A controller reads as a standard pad: sticks with down positive, every button by position,
    /// except View, which opens Noodle's menu.
    func testAControllerReadsAsAStandardPad() throws {
        let controller = GCController.withExtendedGamepad()
        let full = try XCTUnwrap(controller.extendedGamepad)
        full.buttonA.setValue(1)
        full.rightTrigger.setValue(0.5)
        full.dpad.setValueForXAxis(-1, yAxis: 0)
        full.leftThumbstick.setValueForXAxis(0.25, yAxis: 1)
        full.buttonOptions?.setValue(1)

        let pads = LentGamepads.pads([controller, GCController.withMicroGamepad()], playing: true)
        XCTAssertEqual(pads.count, 1)
        let pad = pads[0]
        XCTAssertEqual(pad.buttons.count, 17)
        XCTAssertEqual(pad.buttons[0], 1)
        XCTAssertEqual(pad.buttons[7], 0.5)
        XCTAssertEqual(pad.buttons[14], 1)
        XCTAssertEqual(pad.buttons[8], 0)
        XCTAssertEqual(pad.axes, [0.25, -1, 0, 0])

        // While Noodle's menu is open the pad stays, let go.
        let paused = LentGamepads.pads([controller], playing: false)
        XCTAssertEqual(paused.count, 1)
        XCTAssertEqual(paused[0].buttons, Array(repeating: 0, count: 17))
        XCTAssertEqual(paused[0].axes, [0, 0, 0, 0])
    }

    /// A page lent pads reads them from `getGamepads()` as real ones and hears them come and go;
    /// a pad it kept from the event follows the controller.
    func testAPageReadsTheLentPads() async throws {
        let configuration = WKWebViewConfiguration()
        NoodletDeviceScreen.configure(configuration, for: NoodletManifest(title: "Game"))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        web.loadHTMLString("""
            <script>
            var heard = [], kept = null;
            addEventListener('gamepadconnected', e => { heard.push('+' + e.gamepad.index); kept = e.gamepad; });
            addEventListener('gamepaddisconnected', e => heard.push('-' + e.gamepad.index));
            </script>
            """, baseURL: nil)
        // Lending to a page that has not run its script yet does nothing, so wait for the page itself.
        let ready = "typeof heard === 'object' && typeof window.__noodleLendPads === 'function'"
        for _ in 0..<200 {
            if try await web.evaluateJavaScript(ready) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        var pad = LentGamepads.Pad(id: "Xbox Wireless Controller", buttons: Array(repeating: 0, count: 17), axes: [0, 0, 0, 0])
        pad.buttons[0] = 1
        _ = try await web.evaluateJavaScript(LentGamepads.script([pad]))
        let read = try await web.evaluateJavaScript("""
            (() => { const p = navigator.getGamepads().filter(Boolean);
              return [p.length, p[0].id, p[0].mapping, p[0].connected, p[0].buttons[0].pressed, p[0].buttons[1].pressed,
                      p[0] instanceof Gamepad, p[0].buttons[0] instanceof GamepadButton, p[0] === kept].join(); })()
            """) as? String
        XCTAssertEqual(read, "1,Xbox Wireless Controller,standard,true,true,false,true,true,true")

        pad.buttons[0] = 0
        pad.axes[0] = 1
        _ = try await web.evaluateJavaScript(LentGamepads.script([pad]))
        let kept = try await web.evaluateJavaScript("[kept.buttons[0].pressed, kept.axes[0]].join()") as? String
        XCTAssertEqual(kept, "false,1")

        _ = try await web.evaluateJavaScript(LentGamepads.script(nil))
        let gone = try await web.evaluateJavaScript("[navigator.getGamepads().filter(Boolean).length, heard.join(' ')].join()") as? String
        XCTAssertEqual(gone, "0,+0 -0")
    }
}
