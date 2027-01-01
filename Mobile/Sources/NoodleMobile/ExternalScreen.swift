// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
import HubLink
import SwiftUI
import UIKit
import WebKit

/// A TV the phone reaches by Screen Mirroring or a cable: an open game plays there while the
/// phone becomes its controller, and otherwise the TV mirrors the phone.
enum ExternalScreen {
    /// Whether a game with `controls` plays on the TV: while iOS has one for it, unless the
    /// person brought it back to the phone.
    static func plays(_ controls: Gamepad?, available: Bool, onPhone: Bool) -> Bool {
        available && controls != nil && !onPhone
    }
}

extension View {
    /// Offers `content` to a connected TV, which shows it while `enabled` and mirrors the phone
    /// otherwise, and keeps `available` saying whether there is a TV. iOS 27 connects a TV only
    /// for a screen that offers it.
    @ViewBuilder func externalScreen(enabled: Binding<Bool>, available: Binding<Bool>,
                                     @ViewBuilder content: @escaping () -> some View) -> some View {
        if #available(iOS 27, *) {
            sceneAccessory {
                ExternalNonInteractiveAccessory(isEnabled: enabled) {
                    ZStack {
                        Color.black
                        content()
                    }
                    .ignoresSafeArea()
                }
                .onAvailabilityChange { available.wrappedValue = $0 }
            }
        } else {
            self
        }
    }
}

/// Shows a view only one screen can hold at a time, such as a noodlet's page: the screen that
/// shows it last takes it, and the one it left going away does not take it along.
struct MovableView: UIViewRepresentable {
    let view: UIView
    var coveredTop: CGFloat = 0

    func makeUIView(context: Context) -> Holder {
        let holder = Holder()
        holder.coveredTop = coveredTop
        holder.hold(view)
        return holder
    }

    func updateUIView(_ holder: Holder, context: Context) {
        holder.coveredTop = coveredTop
        if holder.held !== view { holder.hold(view) }
    }

    final class Holder: UIView {
        private(set) weak var held: UIView?
        var coveredTop: CGFloat = 0 {
            didSet { if oldValue != coveredTop { setNeedsLayout() } }
        }

        func hold(_ view: UIView) {
            held = view
            addSubview(view)
            setNeedsLayout()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let held, held.superview === self else { return }
            held.frame = bounds
            guard let web = held as? WKWebView, coveredTop > 0 || web.obscuredContentInsets.top > 0 else { return }
            let scroll = web.scrollView
            // The page reaches the clock. Reserve the full covered region for fixed elements,
            // but only add the part UIKit hasn't already included in the scroll inset.
            let top = coveredTop > 0 ? safeAreaInsets.top + coveredTop : 0
            let automatic = max(0, scroll.adjustedContentInset.top - scroll.contentInset.top)
            let inset = max(0, top - automatic)
            guard web.obscuredContentInsets.top != top || scroll.contentInset.top != inset else { return }
            let atTop = scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 0.5
            scroll.topEdgeEffect.style = coveredTop > 0 ? .soft : .automatic
            web.obscuredContentInsets.top = top
            scroll.contentInset.top = inset
            scroll.verticalScrollIndicatorInsets.top = coveredTop
            if atTop || !scroll.isScrollEnabled { scroll.contentOffset.y = -scroll.adjustedContentInset.top }
        }
    }
}

/// Moves a game between the TV and the phone, or asks for a TV when there is none.
struct TVButton: View {
    let onTV: Bool
    let available: Bool
    @Binding var onPhone: Bool
    @Binding var connecting: Bool

    var body: some View {
        if #available(iOS 27, *) {
            if onTV {
                let model = UIDevice.current.model
                Button("Show on \(model)", systemImage: model == "iPad" ? "ipad" : "iphone") { onPhone = true }
            } else {
                Button("Show on TV", systemImage: "tv") {
                    if available { onPhone = false } else { connecting = true }
                }
            }
        }
    }
}

extension View {
    func tvConnectionAlert(isPresented: Binding<Bool>) -> some View {
        alert("No TV Connected", isPresented: isPresented) {
            Button("OK") {}
        } message: {
            Text("Turn on Screen Mirroring in Control Center, or connect a TV with a cable.")
        }
    }
}

/// A game controller connected to the phone, as the phone lists it while a game plays on the TV.
struct ConnectedController: Identifiable {
    let id: ObjectIdentifier
    let name: String
    let symbol: String
    let battery: String?

    /// The game controllers among `controllers`, leaving out remotes and the like.
    static func list(_ controllers: [GCController]) -> [Self] {
        controllers.filter { $0.extendedGamepad != nil }.map { controller in
            let battery = controller.battery.flatMap {
                $0.batteryState == .unknown ? nil : batterySymbol(level: $0.batteryLevel, charging: $0.batteryState == .charging)
            }
            return Self(id: ObjectIdentifier(controller), name: controller.vendorName ?? controller.productCategory,
                        symbol: symbol(for: controller.productCategory), battery: battery)
        }
    }

    static func symbol(for category: String) -> String {
        switch category {
        case GCProductCategoryXboxOne: "logo.xbox"
        case GCProductCategoryDualSense, GCProductCategoryDualShock4: "logo.playstation"
        default: "gamecontroller.fill"
        }
    }

    static func batterySymbol(level: Float, charging: Bool) -> String {
        charging ? "battery.100percent.bolt" : "battery.\(Int((level * 4).rounded()) * 25)percent"
    }
}

/// The controllers playing, in place of on-screen controls the phone no longer needs.
struct ConnectedControllersView: View {
    /// Bumped as controllers come and go.
    @State private var changes = 0

    var body: some View {
        // Batteries report no changes, so they are read again now and then.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let _ = changes
            VStack(alignment: .leading, spacing: 20) {
                ForEach(ConnectedController.list(GCController.controllers())) { controller in
                    HStack(spacing: 14) {
                        Image(systemName: controller.symbol).font(.title).frame(width: 44)
                        Text(controller.name).font(.title3)
                        if let battery = controller.battery { Image(systemName: battery).foregroundStyle(.secondary) }
                    }
                }
            }
            .foregroundStyle(.white)
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in changes += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in changes += 1 }
    }
}

/// The noodlets beside the one playing, which the controller's View button shows over a game on the TV
/// to switch to another or close the game, without touching the phone.
struct NoodletMenu {
    enum Item: Equatable { case noodlet(LiveItem), closeGame }
    enum Action: Equatable { case move(Int), resume, open(LiveItem), closeGame }

    var choices: [LiveItem] = []
    var current: LinkSource?
    /// Opened from Play, whose stack of cards it shows.
    var fromPlay = false
    var open: (LiveItem) -> Void = { _ in }

    var items: [Item] { choices.map(Item.noodlet) + (fromPlay ? [] : [.closeGame]) }

    /// The game playing, where the menu opens.
    var start: Int { choices.firstIndex { $0.id == current } ?? 0 }

    func respond(to input: HardwareGamepad.MenuInput, at index: Int) -> Action {
        switch input {
        case .left: return .move(max(index - 1, 0))
        case .right: return .move(min(index + 1, items.count - 1))
        case .up, .down, .leftShoulder, .rightShoulder: return .move(index)
        case .back: return .resume
        case .choose:
            switch items[index] {
            case .noodlet(let item): return item.id == current ? .resume : .open(item)
            case .closeGame: return .closeGame
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var noodletMenu: @MainActor () -> NoodletMenu = { NoodletMenu() }
    /// Closes a noodlet opened somewhere other than a conversation, in place of dismissing its screen.
    @Entry var closeNoodlet: (() -> Void)?
}

/// The menu over the game on the TV: a row of cards, the chosen one raised.
struct NoodletMenuView: View {
    let menu: NoodletMenu
    let selected: Int

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.55)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 28) {
                        ForEach(Array(menu.items.enumerated()), id: \.offset) { index, item in
                            card(item, chosen: index == selected).id(index)
                        }
                    }
                    .padding(.horizontal, 60)
                    .padding(.vertical, 40)
                }
                .onChange(of: selected, initial: true) { withAnimation { proxy.scrollTo(selected, anchor: .center) } }
            }
            .padding(.bottom, 40)
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private func card(_ item: NoodletMenu.Item, chosen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.12))
                switch item {
                case .noodlet(let item):
                    if let data = item.image, let image = DecodedImages.picture(data) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: item.symbol).font(.system(size: 48))
                    }
                case .closeGame:
                    Image(systemName: "xmark").font(.system(size: 48))
                }
            }
            .frame(width: 300, height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white, lineWidth: chosen ? 4 : 0))
            Text(title(item)).font(.title3.weight(chosen ? .semibold : .regular)).lineLimit(1)
        }
        .frame(width: 300)
        .scaleEffect(chosen ? 1.08 : 1)
        .opacity(chosen ? 1 : 0.7)
        .animation(.easeOut(duration: 0.15), value: chosen)
    }

    private func title(_ item: NoodletMenu.Item) -> String {
        switch item {
        case .noodlet(let item): item.title
        case .closeGame: "Close Game"
        }
    }
}

/// The menu a noodlet opens from the controller's View button, on the TV while the noodlet plays
/// there and on the phone otherwise; while it is open the controller steers it instead of the noodlet.
@MainActor @Observable final class GameMenu {
    /// One order for both screens and every input until dismissal. Opening a game
    /// can move it to the front of Recents while the controller is attached.
    private(set) var snapshot: NoodletMenu?
    @ObservationIgnored private weak var controller: HardwareGamepad?

    /// Give the phone the console controls even if the physical controller disappears.
    static let phonePad = Gamepad(pads: ConsolePad.gamepad.pads,
                                  buttons: ConsolePad.gamepad.buttons + [.init(key: "escape", label: "B")])

    func phoneKey(_ change: GamepadKeyChange) {
        guard change.pressed, selected != nil else { return }
        if change.key == "escape" { controller?.menu?(.back) }
        else if let input = ConsolePad.input(for: change) { controller?.menu?(input) }
    }

    func select(_ index: Int) {
        guard snapshot?.items.indices.contains(index) == true else { return }
        homeFocused = false
        selected = index
    }

    func activate(_ index: Int) {
        guard index == selected else { return }
        homeFocused = false
        controller?.menu?(.choose)
    }

    func home() {
        guard snapshot?.fromPlay == true else { return }
        homeFocused = true
        controller?.menu?(.choose)
    }

    /// Keep the card in place while Home has focus, so Down returns to it.
    private(set) var homeFocused = false

    /// The card chosen while the menu is open, or nil while closed.
    private(set) var selected: Int?

    /// Answers the View button of the controller `hardware` follows.
    func follow(hardware: HardwareGamepad, menu: @escaping @MainActor () -> NoodletMenu, close: @escaping () -> Void) {
        hardware.onView = { [weak self, weak hardware] in
            guard let self, let hardware else { return }
            if self.selected == nil {
                let choices = menu()
                // Without View, HardwareGamepad calls here only for a one-second
                // Menu hold. A tap still goes to the game.
                if choices.fromPlay && !hardware.hasView { return close() }
                self.present(choices, hardware: hardware, close: close)
            } else {
                self.dismiss(hardware)
            }
        }
    }

    func present(_ choices: NoodletMenu, hardware: HardwareGamepad, close: @escaping () -> Void) {
        snapshot = choices
        controller = hardware
        selected = choices.start
        homeFocused = choices.fromPlay && choices.choices.isEmpty
        hardware.menu = { [weak self, weak hardware] input in
            guard let hardware else { return }
            self?.respond(to: input, hardware: hardware, close: close)
        }
    }

    private func respond(to input: HardwareGamepad.MenuInput, hardware: HardwareGamepad, close: () -> Void) {
        guard let selected, let menu = snapshot else { return }
        if menu.fromPlay {
            if input == .up { homeFocused = true; return }
            if homeFocused {
                switch input {
                case .down: homeFocused = menu.choices.isEmpty
                case .choose: dismiss(hardware); close()
                case .back: dismiss(hardware)
                default: break
                }
                return
            }
        }
        switch menu.respond(to: input, at: selected) {
        case .move(let index): self.selected = index
        case .resume: dismiss(hardware)
        case .open(let item): dismiss(hardware); menu.open(item)
        case .closeGame: dismiss(hardware); close()
        }
    }

    private func dismiss(_ hardware: HardwareGamepad) {
        selected = nil
        homeFocused = false
        snapshot = nil
        controller = nil
        hardware.menu = nil
    }
}

/// Keep menu presses separate from game keys, including a thumb held across the switch.
struct PlayerControls: View {
    let controls: Gamepad?
    let menu: GameMenu
    let onTV, haptics: Bool
    let send: (GamepadKeyChange) -> Void
    @State private var held = Set<String>()

    var body: some View {
        if onTV && menu.selected != nil {
            GamepadOverlay(gamepad: GameMenu.phonePad, haptics: haptics, onKey: menu.phoneKey)
        } else if let controls {
            GamepadOverlay(gamepad: controls, haptics: haptics) { change in
                if change.pressed { held.insert(change.key) } else { held.remove(change.key) }
                send(change)
            }
            .onDisappear {
                GamepadKeyChange.changes(from: held, to: []).forEach(send)
                held.removeAll()
            }
        }
    }
}

/// The menu over the game on the TV. It watches the menu itself, since the TV's content is not
/// built again for every change on the phone.
struct GameMenuOverlay: View {
    let gameMenu: GameMenu
    /// Whether it is on the TV, rather than over the game on the phone or iPad.
    let onTV: Bool

    var body: some View {
        if let selected = gameMenu.selected, let menu = gameMenu.snapshot {
            if menu.fromPlay {
                ConsoleMenuView(menu: menu, selected: selected, homeFocused: gameMenu.homeFocused, onTV: onTV,
                                select: gameMenu.select, activate: gameMenu.activate, home: gameMenu.home)
            } else { NoodletMenuView(menu: menu, selected: selected) }
        }
    }
}

/// The controllers in hand as Gamepad API pads, lent to a game on the TV: WebKit gives a page
/// controllers only while it is the first responder, which a page in the TV's window, never the
/// key one, cannot be.
enum LentGamepads {
    struct Pad: Codable, Equatable {
        var id: String
        /// In the standard layout: A, B, X, Y, bumpers, triggers, View, Menu, stick presses, d-pad, home.
        var buttons: [Float]
        /// Each stick across and then down.
        var axes: [Float]
    }

    /// One pad for each game controller; while the game is not `playing`, as with Noodle's menu
    /// open over it, they stay but are let go.
    static func pads(_ controllers: [GCController], playing: Bool) -> [Pad] {
        controllers.compactMap { controller in
            guard let full = controller.extendedGamepad else { return nil }
            // View opens Noodle's menu and the system takes home, so the game sees neither.
            let buttons = [full.buttonA, full.buttonB, full.buttonX, full.buttonY, full.leftShoulder, full.rightShoulder,
                           full.leftTrigger, full.rightTrigger, nil, full.buttonMenu, full.leftThumbstickButton,
                           full.rightThumbstickButton, full.dpad.up, full.dpad.down, full.dpad.left, full.dpad.right, nil]
            let axes = [full.leftThumbstick.xAxis.value, -full.leftThumbstick.yAxis.value,
                        full.rightThumbstick.xAxis.value, -full.rightThumbstick.yAxis.value]
            return Pad(id: controller.vendorName ?? controller.productCategory,
                       buttons: buttons.map { playing ? $0?.value ?? 0 : 0 }, axes: playing ? axes : [0, 0, 0, 0])
        }
    }

    /// Gives the page `pads` in place of WebKit's, or nil to give it WebKit's back.
    static func script(_ pads: [Pad]?) -> String {
        let json = pads.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        return "window.__noodleLendPads && window.__noodleLendPads(\(json)); 0"
    }
}

/// Lends a game on the TV the controllers in hand, reading them every frame and telling the page
/// only what changed.
@MainActor final class GamepadLender: NSObject {
    private var web: WKWebView?
    private var playing: () -> Bool = { true }
    private var link: CADisplayLink?
    private var lent: [LentGamepads.Pad]?

    func lend(to web: WKWebView, playing: @escaping () -> Bool) {
        self.web = web
        self.playing = playing
        guard link == nil else { return }
        link = CADisplayLink(target: self, selector: #selector(read))
        link?.add(to: .main, forMode: .common)
    }

    /// Gives the page WebKit's controllers back.
    func stop() {
        link?.invalidate()
        link = nil
        if lent != nil { web?.evaluateJavaScript(LentGamepads.script(nil)) }
        lent = nil
        web = nil
    }

    @objc private func read() {
        let pads = LentGamepads.pads(GCController.controllers(), playing: playing())
        guard pads != lent else { return }
        lent = pads
        web?.evaluateJavaScript(LentGamepads.script(pads))
    }
}
