// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
@testable import Surface
import Testing

/// While a game plays on a TV, the controller's View button opens Noodle's menu, and the
/// controller steers the menu instead of the game until it closes.
@MainActor struct ControllerMenuTests {
    private let game = Gamepad(pads: [Gamepad.Pad(left: "left", right: "right")], buttons: [Gamepad.Button(key: "space")])

    @Test func theViewButtonAsksForTheMenu() async throws {
        let controller = GCController.withExtendedGamepad()
        let view = try #require(controller.extendedGamepad?.buttonOptions)
        var asked = 0
        let hardware = HardwareGamepad()
        hardware.available = { controller }
        hardware.attach(game) { _ in }
        hardware.onView = { asked += 1 }

        view.setValue(1)
        await Self.settle { asked == 1 }
        #expect(asked == 1)
        hardware.detach()
    }

    /// A game reading controllers itself declares no keys, and still gets the menu.
    @Test func aGameWithoutKeysStillGetsTheViewButton() async throws {
        let controller = GCController.withExtendedGamepad()
        let view = try #require(controller.extendedGamepad?.buttonOptions)
        var asked = 0, keys = 0
        let hardware = HardwareGamepad()
        hardware.available = { controller }
        hardware.attach(Gamepad()) { _ in keys += 1 }
        hardware.onView = { asked += 1 }

        controller.extendedGamepad?.buttonA.setValue(1)
        view.setValue(1)
        await Self.settle { asked == 1 }
        #expect(asked == 1)
        #expect(keys == 0)
        hardware.detach()
    }

    @Test func theMenuTakesTheControllerFromTheGame() async throws {
        let controller = GCController.withExtendedGamepad()
        let pad = try #require(controller.extendedGamepad)
        var keys: [GamepadKeyChange] = [], moves: [HardwareGamepad.MenuInput] = []
        let hardware = HardwareGamepad()
        hardware.available = { controller }
        hardware.attach(game) { keys.append($0) }

        pad.buttonA.setValue(1)
        await Self.settle { keys.count == 1 }
        // A key held as the menu opens is let go, or the game would keep it down.
        hardware.menu = { moves.append($0) }
        #expect(keys.last == GamepadKeyChange(key: "space", pressed: false))
        pad.buttonA.setValue(0)

        pad.dpad.setValueForXAxis(0, yAxis: -1)
        pad.dpad.setValueForXAxis(0, yAxis: 0)
        pad.leftThumbstick.setValueForXAxis(1, yAxis: 0)
        pad.buttonA.setValue(1)
        pad.buttonB.setValue(1)
        await Self.settle { moves.count == 4 }
        #expect(moves == [.down, .right, .choose, .back])
        #expect(keys.count == 2)

        // Closed, the controller plays the game again.
        hardware.menu = nil
        pad.buttonA.setValue(0)
        pad.buttonA.setValue(1)
        await Self.settle { keys.count == 3 }
        #expect(keys.last == GamepadKeyChange(key: "space", pressed: true))
        hardware.detach()
    }

    @Test func holdingTheLaunchButtonDoesNotSendAnotherChoiceToAQuestion() async throws {
        let controller = GCController.withExtendedGamepad()
        let button = try #require(controller.extendedGamepad?.buttonA)
        let hardware = HardwareGamepad()
        hardware.available = { controller }
        var inputs: [HardwareGamepad.MenuInput] = []
        hardware.menu = { inputs.append($0) }
        hardware.attach(game) { _ in }
        defer { hardware.detach() }

        button.setValue(1)
        await Self.settle { inputs.count == 1 }
        hardware.menu = { inputs.append($0) }
        button.setValue(1)
        try await Task.sleep(for: .milliseconds(1100))
        button.setValue(0)
        await Self.settle()
        #expect(inputs == [.choose])
        button.setValue(1)
        await Self.settle { inputs.count >= 2 }
        #expect(inputs == [.choose, .choose])
    }

    /// A connected controller counts before it is pressed, so the phone can stay awake for a game
    /// that reads no keys from it.
    @Test func aConnectedControllerIsKnownBeforeItIsPressed() {
        let controller = GCController.withExtendedGamepad()
        let hardware = HardwareGamepad()
        hardware.available = { controller }
        #expect(!hardware.hasController)
        hardware.attach(Gamepad()) { _ in }
        #expect(hardware.hasController)
        hardware.detach()
        #expect(!hardware.hasController)
    }

    @Test func playRepeatsAndStopsWhenTheControllerDisconnects() async throws {
        var current: GCController? = GCController.withExtendedGamepad()
        let pad = try #require(current?.extendedGamepad)
        let hardware = HardwareGamepad()
        hardware.available = { current }
        hardware.repeatsDirections = true
        var moves: [HardwareGamepad.MenuInput] = []
        hardware.menu = { moves.append($0) }
        hardware.attach(Gamepad()) { _ in }
        defer { hardware.detach() }
        pad.leftThumbstick.setValueForXAxis(1, yAxis: 0)
        try await Task.sleep(for: .milliseconds(630))
        #expect(moves.count >= 2 && moves.allSatisfy { $0 == .right })
        current = nil
        NotificationCenter.default.post(name: .GCControllerDidDisconnect, object: nil)
        let count = moves.count
        try await Task.sleep(for: .milliseconds(250))
        #expect(moves.count == count)
        #expect(!hardware.hasController)
        current = GCController.withExtendedGamepad()
        NotificationCenter.default.post(name: .GCControllerDidConnect, object: current)
        current?.extendedGamepad?.dpad.setValueForXAxis(0, yAxis: 1)
        await Self.settle { moves.last == .up }
        #expect(moves.last == .up)
    }

    @Test func onlyAHoldTakesMenuFromAGameWithoutView() async throws {
        let hardware = HardwareGamepad()
        var keys: [GamepadKeyChange] = [], exits = 0
        hardware.prepare(game) { keys.append($0) }
        hardware.onView = { exits += 1 }
        hardware.menuButton(true, key: "escape")
        hardware.menuButton(false, key: "escape")
        #expect(keys.map(\.pressed) == [true, false])
        hardware.menuButton(true, key: "escape")
        try await Task.sleep(for: .milliseconds(1200))
        hardware.menuButton(false, key: "escape")
        #expect(exits == 1)
        #expect(keys.count == 2)
    }

    @Test func bAndMenuBothCancelLoadingWithoutPressingGameKeys() async throws {
        let controller = GCController.withExtendedGamepad()
        let pad = try #require(controller.extendedGamepad)
        let hardware = HardwareGamepad()
        var moves: [HardwareGamepad.MenuInput] = [], keys: [GamepadKeyChange] = []
        hardware.available = { controller }
        hardware.attach(Gamepad(buttons: [.init(key: "a"), .init(key: "b")], menu: "escape")) { keys.append($0) }
        defer { hardware.detach() }
        hardware.menu = { moves.append($0) }
        pad.buttonB.setValue(1)
        pad.buttonB.setValue(0)
        pad.buttonMenu.setValue(1)
        pad.buttonMenu.setValue(0)
        await Self.settle { moves.count == 2 }
        #expect(moves == [.back, .back])
        #expect(keys.isEmpty)
    }

    @Test func escapeGoesToTheGameOnTapAndToPlayOnHold() async throws {
        let hardware = HardwareGamepad()
        var keys: [GamepadKeyChange] = [], exits = 0
        hardware.onView = { exits += 1 }
        hardware.prepare(Gamepad(menu: "escape")) { keys.append($0) }
        hardware.playEscape(true)
        #expect(keys.isEmpty)
        hardware.playEscape(false)
        #expect(keys.map(\.key) == ["escape", "escape"])
        #expect(keys.map(\.pressed) == [true, false])
        hardware.playEscape(true)
        try await Task.sleep(for: .milliseconds(1200))
        hardware.playEscape(false)
        #expect(keys.count == 2 && exits == 1)
        hardware.prepare(Gamepad()) { keys.append($0) }
        hardware.playEscape(true)
        #expect(keys.count == 2 && exits == 2)
    }

    /// Controller handlers arrive on the main queue: waits for `done`, or a moment for nothing to arrive.
    private static func settle(until done: () -> Bool = { false }) async {
        for _ in 0..<40 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
