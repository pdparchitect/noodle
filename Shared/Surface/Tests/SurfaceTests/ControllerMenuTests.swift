// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
@testable import Surface
import Testing

/// While a game plays on a TV, the controller's View button opens Noodle's menu, and the
/// controller steers the menu instead of the game until it closes.
@MainActor struct ControllerMenuTests {
    private let game = Gamepad(pads: [Gamepad.Pad(left: "left", right: "right")], buttons: [Gamepad.Button(key: "space")])

    @Test func shouldersSteerShelvesAndReturnToTheGame() async throws {
        let controller = GCController.withExtendedGamepad()
        let pad = try #require(controller.extendedGamepad)
        let hardware = HardwareGamepad()
        hardware.available = { controller }
        var inputs: [HardwareGamepad.MenuInput] = [], keys: [GamepadKeyChange] = []
        hardware.attach(Gamepad(buttons: ["a", "b", "x", "y", "l", "r"].map { Gamepad.Button(key: $0) })) { keys.append($0) }
        #expect(hardware.shoulderSymbols?.left == pad.leftShoulder.sfSymbolsName)
        #expect(hardware.shoulderSymbols?.right == pad.rightShoulder.sfSymbolsName)
        hardware.menu = { inputs.append($0) }
        for button in [pad.leftShoulder, pad.rightShoulder] {
            button.setValue(1)
            button.setValue(0)
        }
        await Self.settle { inputs.count == 2 }
        #expect(inputs == [.leftShoulder, .rightShoulder] && keys.isEmpty)
        hardware.menu = nil
        for button in [pad.leftShoulder, pad.rightShoulder] {
            button.setValue(1)
            button.setValue(0)
        }
        await Self.settle { keys.count == 4 }
        #expect(keys.map(\.key) == ["l", "l", "r", "r"])
        #expect(keys.map(\.pressed) == [true, false, true, false])
        #expect(inputs.count == 2)
        hardware.detach()
        #expect(hardware.shoulderSymbols == nil)
    }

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
        await Self.settle(within: .milliseconds(400)) { inputs.count != 1 }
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
        await Self.settle { moves.count >= 2 }
        #expect(moves.count >= 2 && moves.allSatisfy { $0 == .right })
        current = nil
        NotificationCenter.default.post(name: .GCControllerDidDisconnect, object: nil)
        let count = moves.count
        // Watch for a stray repeat across two full repeat intervals.
        await Self.settle(within: .milliseconds(250)) { moves.count != count }
        #expect(moves.count == count)
        #expect(!hardware.hasController)
        current = GCController.withExtendedGamepad()
        NotificationCenter.default.post(name: .GCControllerDidConnect, object: current)
        current?.extendedGamepad?.dpad.setValueForXAxis(0, yAxis: 1)
        await Self.settle { moves.last == .up }
        #expect(moves.last == .up)
    }

    @Test func onlyAHoldTakesMenuFromAGameWithoutView() {
        let hardware = HardwareGamepad()
        var keys: [GamepadKeyChange] = [], exits = 0
        hardware.prepare(game) { keys.append($0) }
        hardware.onView = { exits += 1 }
        hardware.menuButton(true, key: "escape", at: 10)
        hardware.menuButton(false, key: "escape", at: 10.999)
        #expect(keys.map(\.pressed) == [true, false])
        hardware.menuButton(true, key: "escape", at: 20)
        hardware.menuButton(false, key: "escape", at: 21)
        #expect(exits == 1 && keys.count == 2)
        hardware.menuButton(true, key: nil, at: 30)
        hardware.menuButton(false, key: nil, at: 31.2)
        #expect(exits == 2 && keys.count == 2)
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

    @Test func escapeGoesToTheGameOnTapAndToPlayOnHold() {
        let hardware = HardwareGamepad()
        var keys: [GamepadKeyChange] = [], exits = 0
        hardware.onView = { exits += 1 }
        hardware.prepare(Gamepad(menu: "escape")) { keys.append($0) }
        hardware.playEscape(true, at: 10)
        #expect(keys.isEmpty)
        hardware.playEscape(false, at: 10.1)
        #expect(keys.map(\.key) == ["escape", "escape"])
        #expect(keys.map(\.pressed) == [true, false])
        hardware.playEscape(true, at: 20)
        hardware.playEscape(false, at: 21.2)
        #expect(keys.count == 2 && exits == 1)
        hardware.prepare(Gamepad()) { keys.append($0) }
        hardware.playEscape(true, at: 30)
        #expect(keys.count == 2 && exits == 2)
    }

    @Test func delayedInputKeepsTheOriginalEdgesOnBothClocks() {
        let hardware = HardwareGamepad()
        var keys: [GamepadKeyChange] = [], exits = 0
        hardware.onView = { exits += 1 }
        hardware.prepare(Gamepad(menu: "escape")) { keys.append($0) }

        // A queued tap may reach the app after an unrelated, later input.
        hardware.playEscape(true, at: 1)
        hardware.menuButton(true, key: "menu", at: 800)
        hardware.menuButton(true, key: "menu", at: 800.9)
        hardware.playEscape(false, at: 1.999)
        #expect(keys.map(\.key) == ["escape", "escape"] && exits == 0)
        hardware.menuButton(false, key: "menu", at: 801.1)
        #expect(exits == 1)
        hardware.menuButton(true, key: "menu", at: 802)
        hardware.playEscape(true, at: 20)
        hardware.playEscape(true, at: 20.8)
        hardware.menuButton(false, key: "menu", at: 802.1)
        #expect(keys.map(\.key) == ["escape", "escape", "menu", "menu"] && exits == 1)
        hardware.playEscape(false, at: 21)
        hardware.playEscape(false, at: 22)
        #expect(keys.count == 4 && exits == 2)
    }

    @Test func theControllerProbeReadsTheButtonEvenBeforeItsCallbackRuns() throws {
        let hardware = HardwareGamepad()
        let controller = GCController.withMicroGamepad()
        let button = try #require(controller.microGamepad?.buttonMenu)
        button.setValue(1)
        let time = controller.physicalInputProfile.lastEventTimestamp
        #expect(hardware.stillPressed(.menu, controller, time))
        button.setValue(0)
        #expect(!hardware.stillPressed(.menu, controller, time))
    }

    @Test func theTimerReturnsOnTheOriginalHoldAndIgnoresItsRelease() {
        let hardware = HardwareGamepad()
        var exits = 0, keys: [GamepadKeyChange] = [], timers: [DispatchWorkItem] = []
        var delays: [TimeInterval] = []
        hardware.prepare(Gamepad(menu: "escape")) { keys.append($0) }
        hardware.onView = { exits += 1 }
        hardware.uptime = { 10.25 }
        hardware.scheduleHold = { delays.append($0); timers.append($1) }
        hardware.stillPressed = { button, _, down in
            switch button {
            case .escape: down == 10
            case .menu: down == 70
            }
        }
        hardware.playEscape(true, at: 10)
        hardware.playEscape(true, at: 10.2)
        hardware.menuButton(true, key: "escape", at: 70, latency: 0.125)
        #expect(delays == [0.75, 0.875] && exits == 0)
        timers[0].perform()
        #expect(exits == 1)
        hardware.playEscape(true, at: 11.1)
        hardware.playEscape(false, at: 11.2)
        #expect(timers.count == 2 && exits == 1 && keys.isEmpty)
        timers[1].perform()
        #expect(exits == 2)
        hardware.menuButton(false, key: "escape", at: 71.2)
        #expect(exits == 2 && keys.isEmpty)
    }

    @Test func queuedReleasesBeatTheTimerEvenWhenDeliveryStalls() {
        let hardware = HardwareGamepad()
        var exits = 0, keys: [GamepadKeyChange] = [], timers: [DispatchWorkItem] = []
        hardware.prepare(Gamepad(menu: "escape")) { keys.append($0) }
        hardware.onView = { exits += 1 }
        hardware.uptime = { 100 }
        hardware.scheduleHold = { delay, work in
            #expect(delay == 0)
            timers.append(work)
        }
        hardware.stillPressed = { _, _, _ in false }
        hardware.playEscape(true, at: 10)
        hardware.menuButton(true, key: "menu", at: 50, latency: 2)
        timers[0].perform()
        timers[1].perform()
        #expect(exits == 0 && keys.isEmpty)
        hardware.playEscape(false, at: 10.1)
        hardware.menuButton(false, key: "menu", at: 50.2)
        #expect(keys.map(\.key) == ["escape", "escape", "menu", "menu"] && exits == 0)
        hardware.playEscape(true, at: 30)
        timers[2].perform()
        hardware.playEscape(false, at: 31)
        #expect(exits == 1 && keys.count == 4)
    }

    @Test func aTimerCannotClaimAnotherPressOrADetachedPlayer() {
        let hardware = HardwareGamepad()
        var exits = 0, timers: [DispatchWorkItem] = []
        hardware.prepare(Gamepad(menu: "escape")) { _ in }
        hardware.onView = { exits += 1 }
        hardware.scheduleHold = { _, work in timers.append(work) }
        hardware.stillPressed = { _, _, _ in true }
        hardware.playEscape(true, at: 1)
        hardware.playEscape(false, at: 1.1)
        hardware.playEscape(true, at: 2)
        #expect(timers[0].isCancelled)
        timers[0].perform()
        #expect(exits == 0)
        hardware.detach()
        #expect(timers[1].isCancelled)
        timers[1].perform()
        hardware.playEscape(false, at: 3)
        #expect(exits == 0)
    }

    /// Controller handlers arrive on the main queue. Only a missing event costs the full timeout.
    private static func settle(within limit: Duration = .seconds(20), until done: () -> Bool) async {
        let deadline = ContinuousClock.now + limit
        while !done(), !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
