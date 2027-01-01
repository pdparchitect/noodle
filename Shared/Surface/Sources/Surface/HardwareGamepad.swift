// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
#endif
import GameController
import Observation

/// A game controller in hand, playing the keys a game declared: the d-pad and left stick steer
/// its first pad, the right stick its second, and buttons go by position from the one under the thumb.
@MainActor @Observable public final class HardwareGamepad {
    /// What the controller in hand has, or nil with none. A connected controller counts once it
    /// is used: the simulator always lists a virtual one, and a paired one may be in a drawer.
    public private(set) var controller: GamepadController?
    /// Whether a controller is connected, used yet or not.
    public private(set) var hasController = false
    @ObservationIgnored private var connectedController: GamepadController?
    @ObservationIgnored private var gamepad: Gamepad?
    @ObservationIgnored private var onKey: (GamepadKeyChange) -> Void = { _ in }
    @ObservationIgnored private var connected: GCController?
    /// What each stick and button holds, so a d-pad and a stick steering the same pad add up.
    @ObservationIgnored private var held: [String: Set<String>] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var windowObservers: [NSObjectProtocol] = []
    /// Where the controller in hand comes from; tests hand over a virtual one.
    @ObservationIgnored var available: () -> GCController? = { GCController.current ?? GCController.controllers().first }
    /// The one game each controller plays: it has a single set of handlers, and a Mac may have several games open.
    private static var players: [ObjectIdentifier: Player] = [:]
    private struct Player { weak var gamepad: HardwareGamepad? }

    public enum MenuInput: Equatable, Sendable { case up, down, left, right, choose, back, leftShoulder, rightShoulder }

    /// What the View button does (Create on PlayStation, − on Switch), which games played with
    /// keys leave free. The home button is no use: the system always takes it.
    @ObservationIgnored public var onView: (() -> Void)?
    /// Buttons with no normal menu action can still skip a presentation.
    @ObservationIgnored public var onOtherMenuButton: (() -> Void)?
    /// Only Play repeats directions. Other menus still move once per tilt.
    @ObservationIgnored public var repeatsDirections = false
    @ObservationIgnored private var repeating: Task<Void, Never>?
    enum ReturnButton { case escape, menu }
    private final class Press {
        let time: TimeInterval
        var returned = false
        var timer: DispatchWorkItem?
        init(_ time: TimeInterval) { self.time = time }
        deinit { timer?.cancel() }
    }
    @ObservationIgnored private var menuDown: [ReturnButton: Press] = [:]
    @ObservationIgnored var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored var scheduleHold: (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    @ObservationIgnored var stillPressed: (ReturnButton, GCController?, TimeInterval) -> Bool = { button, controller, down in
        switch button {
        case .escape:
            #if os(macOS)
            guard CGEventSource.keyState(.combinedSessionState, key: 53) else { return false }
            // A second press may already be down behind a queued release. Do not consume it.
            if let up = NSApp?.nextEvent(matching: .keyUp, until: .distantPast, inMode: .default, dequeue: false),
               up.timestamp >= down { return false }
            return true
            #else
            return false
            #endif
        case .menu:
            guard let controller else { return false }
            if let input = controller.input.buttons[GCInputButtonMenu]?.pressedInput {
                return input.isPressed && input.lastPressedStateTimestamp == down
            }
            let menu = controller.extendedGamepad?.buttonMenu ?? controller.microGamepad?.buttonMenu
            return menu?.isPressed == true && controller.physicalInputProfile.lastEventTimestamp == down
        }
    }
    public private(set) var usesEscape = false
    public private(set) var category: String?
    public private(set) var hasView = false
    /// The device supplies the button glyphs, including its own naming and remapping.
    public private(set) var shoulderSymbols: (left: String, right: String)?

    /// While set, the controller steers this menu instead of the game, whose keys are let go.
    @ObservationIgnored public var menu: ((MenuInput) -> Void)? {
        didSet {
            if menu != nil { menuDown.removeAll(); set([:]) }
            resetDirections()
        }
    }
    /// Where each stick and d-pad points in the menu, so holding one moves once.
    @ObservationIgnored private var pointing: [String: MenuInput] = [:]

    public init() {}

    public func attach(_ gamepad: Gamepad, onKey: @escaping (GamepadKeyChange) -> Void) {
        prepare(gamepad, onKey: onKey)
        if observers.isEmpty {
            let center = NotificationCenter.default
            for name in [NSNotification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.connect() }
                })
            }
        }
        connect()
    }

    #if os(macOS)
    /// On a Mac, plays only while `window` is the key one, and lets go of whatever it holds as
    /// the window goes to the back.
    public func attach(_ gamepad: Gamepad, in window: NSWindow, onKey: @escaping (GamepadKeyChange) -> Void) {
        prepare(gamepad, onKey: onKey)
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        let center = NotificationCenter.default
        windowObservers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.play() }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopPlaying() }
            },
        ]
        if window.isKeyWindow { play() }
    }

    private func play() {
        guard let gamepad else { return }
        attach(gamepad, onKey: onKey)
    }
    #endif

    public func detach() {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        stopPlaying()
    }

    private func stopPlaying() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        use(nil)
    }

    func prepare(_ gamepad: Gamepad, onKey: @escaping (GamepadKeyChange) -> Void) {
        if self.gamepad != gamepad { menuDown.removeAll() }
        usesEscape = gamepad.menu == "escape"
        self.gamepad = gamepad
        self.onKey = onKey
    }

    /// What the connected controller has, taking over once it is used; nil gives the screen back.
    func offer(_ next: GamepadController?) {
        set([:])
        resetDirections()
        menuDown.removeAll()
        category = connected?.productCategory
        hasView = connected?.extendedGamepad?.buttonOptions != nil
        shoulderSymbols = connected?.extendedGamepad.map { pad in
            let xbox = category == GCProductCategoryXboxOne
            return (pad.leftShoulder.sfSymbolsName ?? (xbox ? "lb.rectangle.roundedbottom" : "l1.rectangle.roundedbottom"),
                    pad.rightShoulder.sfSymbolsName ?? (xbox ? "rb.rectangle.roundedbottom" : "r1.rectangle.roundedbottom"))
        }
        connectedController = next
        controller = nil
        hasController = next != nil
    }

    private func connect() { use(available()) }

    private func use(_ next: GCController?) {
        if let connected, connected !== next { release(connected) }
        connected = next
        guard let next, let gamepad else { offer(nil); return }
        if let other = Self.players[ObjectIdentifier(next)]?.gamepad, other !== self { other.yield() }
        Self.players[ObjectIdentifier(next)] = Player(gamepad: self)
        let pads = gamepad.pads
        func steer(_ source: String, pad index: Int) -> GCControllerDirectionPadValueChangedHandler? {
            { [weak self] _, x, y in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.menu != nil {
                        if index == 0 { self.point(source, x: x, y: y) }
                    } else if index < pads.count {
                        self.set(source, pads[index].held(x: x, y: y))
                    }
                }
            }
        }
        func press(_ source: String, _ key: String?, menu input: MenuInput? = nil) -> GCControllerButtonValueChangedHandler? {
            { [weak self] _, _, pressed in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let menu = self.menu {
                        guard pressed else { return }
                        if let input { menu(input) } else { self.onOtherMenuButton?() }
                    } else if let key {
                        self.set(source, pressed ? [key] : [])
                    }
                }
            }
        }
        func watchMenu(_ button: GCControllerButtonInput) {
            // Use the timestamp of the button edge, not the time the main queue runs its handler.
            if let input = next.input.buttons[GCInputButtonMenu]?.pressedInput {
                input.pressedDidChangeHandler = { [weak self] _, input, pressed in
                    let time = input.lastPressedStateTimestamp
                    let latency = input.lastPressedStateLatency
                    MainActor.assumeIsolated { self?.menuButton(pressed, key: gamepad.menu, at: time, latency: latency) }
                }
            } else {
                // Virtual and older profiles may expose Menu only on the gamepad.
                button.pressedChangedHandler = { [weak self, weak next] _, _, pressed in
                    guard let time = next?.physicalInputProfile.lastEventTimestamp else { return }
                    MainActor.assumeIsolated { self?.menuButton(pressed, key: gamepad.menu, at: time) }
                }
            }
        }
        var buttons: [GCControllerButtonInput]
        if let full = next.extendedGamepad {
            full.dpad.valueChangedHandler = steer("dpad", pad: 0)
            full.leftThumbstick.valueChangedHandler = steer("left stick", pad: 0)
            full.rightThumbstick.valueChangedHandler = steer("right stick", pad: 1)
            buttons = [full.buttonA, full.buttonB, full.buttonX, full.buttonY, full.leftShoulder, full.rightShoulder,
                       full.leftTrigger, full.rightTrigger]
            full.leftThumbstickButton?.pressedChangedHandler = press("left stick button", nil)
            full.rightThumbstickButton?.pressedChangedHandler = press("right stick button", nil)
            watchMenu(full.buttonMenu)
            full.buttonOptions?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated {
                    guard let self, pressed else { return }
                    if self.menu != nil, let other = self.onOtherMenuButton { other() }
                    else { self.onView?() }
                }
            }
            offer(GamepadController(pads: 2, buttons: buttons.indices.map(String.init), menu: true))
        } else if let remote = next.microGamepad {
            remote.dpad.valueChangedHandler = steer("dpad", pad: 0)
            buttons = [remote.buttonA, remote.buttonX]
            watchMenu(remote.buttonMenu)
            offer(GamepadController(pads: 1, buttons: buttons.indices.map(String.init), menu: true))
        } else {
            offer(nil)
            return
        }
        for (index, button) in buttons.enumerated() {
            let input: MenuInput? = switch index {
            case 0: .choose
            case 1: .back
            case 4: .leftShoulder
            case 5: .rightShoulder
            default: nil
            }
            button.pressedChangedHandler = press("button \(index)", index < gamepad.buttons.count ? gamepad.buttons[index].key : nil,
                                                 menu: input)
        }
    }

    /// A controller without View can hold Menu to return. A tap still belongs to the game.
    func menuButton(_ pressed: Bool, key: String?, at time: TimeInterval, latency: TimeInterval = 0) {
        if let menu {
            if pressed { menu(.back) }
        } else if !hasView, onView != nil {
            menuPress(.menu, pressed, key: key, at: time, latency: latency)
        } else if let key {
            set("menu", pressed ? [key] : [])
        }
    }

    public func playEscape(_ pressed: Bool, at time: TimeInterval) {
        if usesEscape {
            menuPress(.escape, pressed, key: "escape", at: time, latency: uptime() - time)
        } else if pressed { onView?() }
    }

    /// A timer can act only on the original press, while it is physically down.
    /// If the release is queued, its timestamp decides even if we process it much later.
    private func menuPress(_ button: ReturnButton, _ pressed: Bool, key: String?, at time: TimeInterval, latency: TimeInterval) {
        if pressed {
            guard menuDown[button] == nil else { return }
            let press = Press(time)
            menuDown[button] = press
            let work = DispatchWorkItem { [weak self, weak press] in
                MainActor.assumeIsolated {
                    guard let self, let press, self.menuDown[button] === press, !press.returned,
                          self.stillPressed(button, self.connected, press.time) else { return }
                    press.returned = true
                    self.onView?()
                }
            }
            press.timer = work
            scheduleHold(max(0, 1 - max(0, latency)), work)
            return
        }
        guard let press = menuDown.removeValue(forKey: button), !press.returned, time >= press.time else { return }
        if time - press.time >= 1 {
            onView?()
        } else if let key {
            let source = button == .escape ? "keyboard" : "menu"
            set(source, [key])
            set(source, [])
        }
    }

    private func resetDirections() {
        pointing = [:]
        repeating?.cancel()
        repeating = nil
    }

    /// A new direction moves immediately. Holding it repeats until release, disconnect or loss of focus.
    private func point(_ source: String, x: Float, y: Float) {
        let way: MenuInput? = max(abs(x), abs(y)) < 0.5 ? nil : abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y > 0 ? .up : .down)
        guard pointing[source] != way else { return }
        pointing[source] = way
        repeating?.cancel()
        if let way { menu?(way) }
        guard repeatsDirections, let direction = way ?? pointing.values.first, menu != nil else { return }
        repeating = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            while !Task.isCancelled, let move = self?.menu {
                move(direction)
                try? await Task.sleep(for: .milliseconds(115))
            }
        }
    }

    /// Another game took the controller: lets go of what this one held, leaving the handlers to it.
    private func yield() {
        connected = nil
        offer(nil)
    }

    private func release(_ old: GCController) {
        guard Self.players[ObjectIdentifier(old)]?.gamepad === self else { return }
        Self.players[ObjectIdentifier(old)] = nil
        old.input.buttons[GCInputButtonMenu]?.pressedInput.pressedDidChangeHandler = nil
        if let full = old.extendedGamepad {
            [full.dpad, full.leftThumbstick, full.rightThumbstick].forEach { $0.valueChangedHandler = nil }
            [full.buttonA, full.buttonB, full.buttonX, full.buttonY, full.leftShoulder, full.rightShoulder, full.leftTrigger,
             full.rightTrigger].forEach { $0.pressedChangedHandler = nil }
            full.leftThumbstickButton?.pressedChangedHandler = nil
            full.rightThumbstickButton?.pressedChangedHandler = nil
            full.buttonMenu.pressedChangedHandler = nil
            full.buttonOptions?.pressedChangedHandler = nil
        } else if let remote = old.microGamepad {
            remote.dpad.valueChangedHandler = nil
            [remote.buttonA, remote.buttonX].forEach { $0.pressedChangedHandler = nil }
            remote.buttonMenu.pressedChangedHandler = nil
        }
    }

    func set(_ source: String, _ keys: Set<String>) {
        if !keys.isEmpty, controller == nil { controller = connectedController }
        GamepadKeyChange.changes(in: &held, setting: source, to: keys).forEach(onKey)
    }

    private func set(_ next: [String: Set<String>]) {
        let before = held.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        held = next
        let after = next.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        GamepadKeyChange.changes(from: before, to: after).forEach(onKey)
    }
}
