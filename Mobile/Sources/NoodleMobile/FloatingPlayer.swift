// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftUI
import WebKit

/// Remember a corner, not a coordinate. The keyboard, a growing draft, a call and rotation all change the free space.
struct FloatingCorner: Equatable {
    var left = false
    var top = true
    var tucked = false

    init(left: Bool = false, top: Bool = true) { self.left = left; self.top = top }

    init(nearest point: CGPoint, in area: CGRect) {
        self.init(left: point.x < area.midX, top: point.y < area.midY)
    }

    func released(from frame: CGRect, by delta: CGSize, in area: CGRect) -> Self {
        let point = CGPoint(x: frame.midX + delta.width, y: frame.midY + delta.height)
        var result = Self(nearest: point, in: area)
        result.tucked = point.x < area.minX || point.x > area.maxX
        return result
    }

    /// Keep a return target on the visible edge even when the composer fills the chat.
    func tabFrame(for picture: CGRect, in area: CGRect, size: CGSize) -> CGRect {
        let width = min(44, size.width), height = min(picture.isEmpty ? 44 : 60, size.height)
        let center = picture.isEmpty ? area.midY : picture.midY
        return CGRect(x: left ? 0 : size.width - width,
                      y: min(max(0, center - height / 2), size.height - height), width: width, height: height)
    }

    func frame(for size: CGSize, in area: CGRect, drag: CGSize = .zero, typing: Bool = false) -> CGRect {
        guard size.width > 0, size.height > 0, area.width >= 112, area.height >= 68 else { return .zero }
        let bounds = area.insetBy(dx: 12, dy: 12)
        let usual = min(0.38, 320 / max(size.width, size.height), bounds.width / size.width)
        let scale = min(typing ? usual / sqrt(2) : usual, bounds.height / size.height)
        let width = max(88, floor(size.width * scale)), height = max(44, floor(size.height * scale))
        let x = (left ? bounds.minX : bounds.maxX - width) + drag.width
        let y = (top ? bounds.minY : bounds.maxY - height) + drag.height
        return CGRect(x: min(max(x, bounds.minX), bounds.maxX - width),
                      y: min(max(y, bounds.minY), bounds.maxY - height), width: width, height: height)
    }
}

struct FloatingButtons: View {
    let title: String
    let restore: () -> Void
    let close: () -> Void
    let move: (FloatingCorner) -> Void
    var strip = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Button(action: restore) { Color.clear.contentShape(Rectangle()) }
                .padding(.top, strip ? 44 : 0)
                .accessibilityHidden(strip)
                .accessibilityLabel("Expand \(title)")
                .accessibilityAction(named: "Move to Top Left") { move(.init(left: true)) }
                .accessibilityAction(named: "Move to Top Right") { move(.init()) }
                .accessibilityAction(named: "Move to Bottom Left") { move(.init(left: true, top: false)) }
                .accessibilityAction(named: "Move to Bottom Right") { move(.init(top: false)) }
            if strip {
                HStack(spacing: 0) {
                    Button(action: close) {
                        Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close \(title)")
                    Spacer(minLength: 0)
                    Button(action: restore) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Expand \(title)")
                    .accessibilityAction(named: "Move to Top Left") { move(.init(left: true)) }
                    .accessibilityAction(named: "Move to Top Right") { move(.init()) }
                    .accessibilityAction(named: "Move to Bottom Left") { move(.init(left: true, top: false)) }
                    .accessibilityAction(named: "Move to Bottom Right") { move(.init(top: false)) }
                }
                .font(.system(size: 15, weight: .semibold))
                .background(Color(.systemBackground), in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
            } else {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(.black.opacity(0.7), in: .circle)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close \(title)")
            }
        }
        .buttonStyle(.plain)
    }
}

/// Keep the same view mounted, with the same viewport, even as its picture shrinks.
struct FloatingStage<Content: View>: View {
    let size: CGSize
    let area: CGRect
    let small: Bool
    let title: String
    let restore: () -> Void
    let close: () -> Void
    var typing = false
    var nativeSize: CGSize?
    var strip = false
    @ViewBuilder let content: () -> Content
    @State private var corner = FloatingCorner()
    @GestureState private var drag = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let viewport = small ? (nativeSize ?? size) : size
        let frame = small ? corner.frame(for: viewport, in: area, drag: drag, typing: typing) : CGRect(origin: .zero, size: size)
        let header: CGFloat = small && strip ? 44 : 0
        let available = max(0, frame.height - header)
        let scale = min(frame.width / max(viewport.width, 1), available / max(viewport.height, 1))
        let needsTab = small && (frame.isEmpty || available == 0)
        let tab = small && (corner.tucked || needsTab)
        let target = tab ? corner.tabFrame(for: needsTab ? .zero : frame, in: area, size: size) : frame
        content()
            .frame(width: viewport.width, height: viewport.height)
            .scaleEffect(scale)
            .allowsHitTesting(!small)
            .accessibilityHidden(small)
            .frame(width: frame.width, height: available)
            .padding(.top, header)
            .background(.black)
            // Keep one modifier identity. In full screen, put its boundary beyond every safe-area edge.
            .clipShape(RoundedRectangle(cornerRadius: small ? 16 : 0)
                .inset(by: small ? 0 : -max(size.width, size.height)))
            .shadow(color: .black.opacity(small ? 0.25 : 0), radius: 7, y: 3)
            .opacity(tab || frame.isEmpty ? 0 : 1)
            .frame(width: target.width, height: target.height)
            .overlay {
                if tab {
                    Button {
                        corner.tucked = false
                        if needsTab { restore() }
                    } label: {
                        Image(systemName: corner.left ? "chevron.right" : "chevron.left")
                            .font(.headline).frame(width: target.width, height: target.height)
                            .background(.regularMaterial, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(needsTab ? "Expand \(title)" : "Show \(title)")
                    .highPriorityGesture(DragGesture().onEnded { _ in corner.tucked = false }, isEnabled: !needsTab)
                } else if small {
                    FloatingButtons(title: title, restore: restore, close: close, move: { corner = $0 }, strip: strip)
                        .highPriorityGesture(DragGesture(coordinateSpace: .global)
                            .updating($drag) { value, drag, _ in drag = value.translation }
                            .onEnded { value in
                                let start = corner.frame(for: viewport, in: area, typing: typing)
                                corner = corner.released(from: start, by: value.translation, in: area)
                            })
                }
            }
            .position(x: target.midX, y: target.midY)
            .animation(reduceMotion ? nil : .snappy, value: corner)
            .animation(reduceMotion ? nil : .snappy, value: small)
    }
}

/// One active view above navigation. Only replacing it changes SwiftUI identity and ends the old session.
@MainActor @Observable final class FloatingPlayer {
    struct Session: Identifiable {
        let id = UUID()
        var hub: ObjectIdentifier?
        var source: LinkSource?
        var title: String
        let view: AnyView
        /// Where Done leads, as back to Library. Gone once the person has moved on to something else.
        var back: (() -> Void)?
    }

    private(set) var active: Session?
    var pending: Session?
    private var mountedID: UUID?
    private var queued: Session?
    private(set) var small = false
    var call = false {
        didSet { if call && !separate { minimize() } }
    }
    var onTV = false
    var picture: CGSize?
    var usesNoodletStrip = false
    weak var page: UIView?
    var separate = false
    var stopSystemPicture: (() -> Void)?
    var systemPicture: Bool { stopSystemPicture != nil }
    var visible: Bool { active != nil && !separate && !systemPicture }
    var coversChat: Bool { visible && !small }

    func open(_ hub: AnyObject?, _ item: LiveItem?, back: (() -> Void)? = nil, @ViewBuilder view: () -> some View) {
        let owner = hub.map(ObjectIdentifier.init)
        if let active, active.source == item?.id, active.hub == owner {
            // The system can finish dismissing PiP after we have already reopened the stream.
            stopSystemPicture?()
            stopSystemPicture = nil
            separate = false
            self.active?.back = back
            restore()
            return
        }
        pending = Session(hub: owner, source: item?.id, title: item?.title ?? "Play", view: AnyView(view()), back: back)
        if active == nil { replace() }
    }

    func changed(to item: LiveItem?, on hub: HubChats?) {
        active?.hub = hub.map(ObjectIdentifier.init)
        active?.source = item?.id
        active?.title = item?.title ?? "Play"
    }

    func mounted(_ id: UUID) {
        if active?.id == id { mountedID = id }
    }

    func owns(_ id: UUID?) -> Bool { id == (active?.id ?? mountedID) }

    /// Wait for the entire old subtree to disappear before giving another page the audio session and orientation.
    func ended(_ id: UUID) {
        guard mountedID == id else { return }
        mountedID = nil
        guard let queued else { return }
        self.queued = nil
        active = queued
    }

    func replace() {
        guard let next = pending else { return }
        active?.back = nil
        close()
        endEditing()
        if mountedID == nil { active = next } else { queued = next }
    }

    func pageStopped() {
        page = nil
        separate = false
        if small { restore() }
    }

    func close() {
        let back = small || separate || onTV ? nil : active?.back
        defer { back?() }
        active = nil
        pending = nil
        queued = nil
        small = false
        separate = false
        onTV = false
        stopSystemPicture = nil
        page = nil
        picture = nil
        usesNoodletStrip = false
    }

    func keepJoined(_ hubs: [ObjectIdentifier]) {
        if let hub = queued?.hub, !hubs.contains(hub) { queued = nil }
        if let hub = pending?.hub, !hubs.contains(hub) { pending = nil }
        if let hub = active?.hub, !hubs.contains(hub) {
            active?.back = nil
            close()
        }
    }

    var canMinimize: Bool {
        coversChat && active?.source != nil && !onTV
    }

    func minimize() {
        guard canMinimize else { return }
        endEditing()
        active?.back = nil
        small = true
    }

    func restore() {
        endEditing()
        small = false
    }

    private func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension EnvironmentValues {
    @Entry var floatingSession: UUID?
    @Entry var floatingPlayer: FloatingPlayer?
}

/// Anchors travel through navigation with the visible conversation, including its multi-line draft and attachments.
struct ChatBounds: PreferenceKey {
    struct Value {
        var top: Anchor<CGPoint>?
        var bottom: Anchor<CGPoint>?
        var typing = false
    }
    static var defaultValue: Value { Value() }
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        if let top = next.top { value.top = top }
        if let bottom = next.bottom { value.bottom = bottom; value.typing = next.typing }
    }
}

struct PlayerLayer: ViewModifier {
    let player: FloatingPlayer
    let hubs: [HubChats]
    @State private var lastSize: CGSize?

    /// Keep a remote display's proportions without asking it for a screen as large as its native pixel count.
    private var viewport: CGSize? {
        guard let picture = player.picture, picture.width > 0, picture.height > 0, let lastSize else { return lastSize }
        let scale = max(lastSize.width, lastSize.height) / max(picture.width, picture.height)
        return CGSize(width: picture.width * scale, height: picture.height * scale)
    }

    func body(content: Content) -> some View {
        let covered = player.coversChat
        content
            .accessibilityHidden(covered)
            .allowsHitTesting(!covered)
            .overlayPreferenceValue(ChatBounds.self) { bounds in
                if let active = player.active {
                    GeometryReader { proxy in
                        let size = proxy.size
                        let top = max(0, bounds.top.map { proxy[$0].y } ?? 52)
                        let bottom = min(size.height, bounds.bottom.map { proxy[$0].y } ?? size.height)
                        let area = CGRect(x: 0, y: top, width: size.width, height: max(0, bottom - top))
                        FloatingStage(size: size, area: area, small: player.small, title: active.title,
                                      restore: player.restore, close: player.close, typing: bounds.typing,
                                      nativeSize: viewport, strip: player.usesNoodletStrip) {
                            active.view
                                .environment(\.floatingSession, active.id)
                                .environment(\.closeNoodlet, player.close)
                                .accessibilityElement(children: .contain)
                                .modifier(PlayerActions())
                                .gesture(NavigationBarSwipe(player: player))
                                .defersSystemGestures(on: player.canMinimize && !player.usesNoodletStrip ? .top : [])
                        }
                        .onAppear { player.mounted(active.id) }
                        .onDisappear { Task { @MainActor in player.ended(active.id) } }
                        .id(active.id)
                        .opacity(player.visible ? 1 : 0)
                        .allowsHitTesting(player.visible)
                        .accessibilityHidden(!player.visible)
                        .onChange(of: size, initial: true) { if !player.small { lastSize = size } }
                        .onChange(of: player.small) { if !player.small { lastSize = size } }
                    }
                }
            }
            .environment(\.floatingPlayer, player)
            .focusedSceneValue(\.activePlayer, player.canMinimize ? player : nil)
            .onChange(of: hubs.map(ObjectIdentifier.init)) { _, ids in player.keepJoined(ids) }
            .onChange(of: hubs.contains { $0.calls.call != nil || !$0.calls.ringing.isEmpty }, initial: true) { _, call in
                player.call = call
            }
            .alert("Close \(player.active?.title ?? "the current view")?", isPresented: Binding(
                get: { player.pending != nil }, set: { _ in }
            )) {
                Button("Cancel", role: .cancel) { player.pending = nil }
                Button("Close and Open", role: .destructive) { player.replace() }
            } message: { Text("Opening \(player.pending?.title ?? "another view") may lose unsaved changes.") }
    }
}

/// Keep the action on Done too, so VoiceOver can reach it when navigating by buttons.
struct PlayerActions: ViewModifier {
    @Environment(\.floatingPlayer) private var player

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if let player, player.canMinimize { Button("Minimize", action: player.minimize) }
        }
    }
}

enum PlayerSwipe {
    @MainActor static func inNavigationBar(_ target: UIView?) -> Bool {
        var view = target
        while let current = view {
            if current is UINavigationBar { return true }
            view = current.superview
        }
        return false
    }

    static func minimizes(_ movement: CGSize) -> Bool {
        movement.height >= 64 && movement.height > abs(movement.width)
    }
}

/// Use the actual navigation bar, including its buttons, regardless of orientation or safe area.
/// Reject touches in the page before recognizing a pan so web games and remote input keep them.
private struct NavigationBarSwipe: UIGestureRecognizerRepresentable {
    let player: FloatingPlayer

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            PlayerSwipe.inNavigationBar(touch.view)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.isEnabled = player.canMinimize
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = player.canMinimize
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: pan.view)
        if pan.state == .ended, PlayerSwipe.minimizes(CGSize(width: delta.x, height: delta.y)) { player.minimize() }
    }
}

/// When navigation is hidden the player draws its own bar. Include the space between controls
/// in its hit area and track the drag beyond the bar without installing a gesture on the game.
struct PlayerBarSwipe: ViewModifier {
    @Environment(\.floatingPlayer) private var player

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(coordinateSpace: .global).onEnded { drag in
                if PlayerSwipe.minimizes(drag.translation) { player?.minimize() }
            }, isEnabled: player?.canMinimize == true)
    }
}

struct PlayerBar<Actions: View>: View {
    let close: () -> Void
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            Button("Done", action: close).modifier(PlayerActions())
            Spacer(minLength: 24)
            ViewThatFits(in: .horizontal) {
                HStack { actions }.fixedSize()
                Menu("More", systemImage: "ellipsis") { actions }
            }
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.glass)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .modifier(PlayerBarSwipe())
    }
}

@MainActor struct PlayerWindowAction: DynamicProperty {
    @Environment(\.floatingPlayer) private var player
    @Environment(\.floatingSession) private var id
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var windows
    @Environment(FloatingWindow.self) private var window

    var option: NoodletOption? {
        if windows, let player, let id, player.active?.id == id, player.canMinimize, player.page != nil {
            return NoodletOption("Open in New Window", "macwindow.badge.plus") {
                window.player = player
                openWindow(id: "noodlet", value: id)
            }
        }
        return nil
    }
}

/// Like a TV, a second iPad window takes the existing page. The original screen retains its download and data connection.
@MainActor @Observable final class FloatingWindow {
    weak var player: FloatingPlayer?
}

struct NoodletWindow: View {
    let id: UUID?
    let window: FloatingWindow
    @Environment(\.dismissWindow) private var dismissWindow
    private var placement = NoodletButtonPreferences()

    @ViewBuilder private func content(_ page: UIView, player: FloatingPlayer) -> some View {
        if player.usesNoodletStrip {
            MovableView(view: page)
                .modifier(NoodletButtonsOverlay(mode: placement.stripSelection, visible: true, playing: true,
                                               onTV: false, controller: false, title: player.active?.title ?? "Noodlet",
                                               height: .constant(0), close: { player.close(); dismissWindow() },
                                               options: { [] }, minimize: { dismissWindow() }, strip: true))
                .noodletStripColor(web: page as? WKWebView, fallback: Color(.systemBackground))
        } else {
            MovableView(view: page)
        }
    }

    var body: some View {
        Group {
            if let player = window.player, id == player.active?.id, let page = player.page {
                content(page, player: player)
                    .onAppear { player.separate = true }
                    .onDisappear {
                        if id == player.active?.id && player.separate {
                            player.separate = false
                            player.minimize()
                        }
                    }
                    .onChange(of: player.separate) { if !player.separate { dismissWindow() } }
            } else {
                Color.clear.onAppear { dismissWindow() }
            }
        }
    }
}

struct NoodletOption {
    let title, symbol: String
    let action: () -> Void

    init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    @MainActor static func play(hasControls: Bool, controller: Bool, controls: Binding<Bool>,
                                onTV: Bool, available: Bool, onPhone: Binding<Bool>, connecting: Binding<Bool>) -> [Self] {
        guard hasControls else { return [] }
        var result = [Self]()
        if !controller && !onTV {
            result.append(Self(controls.wrappedValue ? "Hide Controls" : "Show Controls", "gamecontroller") {
                controls.wrappedValue.toggle()
            })
        }
        if #available(iOS 27, *) {
            if onTV {
                result.append(Self("Show on \(UIDevice.current.model)", ThisDevice.symbol()) { onPhone.wrappedValue = true })
            } else {
                result.append(Self("Play on TV", "tv") {
                    if available { onPhone.wrappedValue = false } else { connecting.wrappedValue = true }
                })
            }
        }
        return result
    }
}

/// A system menu can remain open long after the finger lifts. Use the display and dismissal
/// callbacks so tapping outside the menu restarts the same timer as choosing an item.
struct NoodletMoreButton: UIViewRepresentable {
    @Binding var mode: NoodletButtons
    let options: [NoodletOption]
    let presented: (Bool) -> Void
    var strip = false

    final class More: UIButton {
        var presented: ((Bool) -> Void)?
        var displaying = false

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                             willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                             animator: UIContextMenuInteractionAnimating?) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            displaying = true
            presented?(true)
        }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                             willEndFor configuration: UIContextMenuConfiguration,
                                             animator: UIContextMenuInteractionAnimating?) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            displaying = false
            presented?(false)
        }
    }

    func makeUIView(context: Context) -> More {
        let button = More(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        button.accessibilityLabel = "More"
        button.tintColor = .label
        return button
    }

    func updateUIView(_ button: More, context: Context) {
        button.presented = presented
        guard !button.displaying else { return }
        let actions: [UIMenuElement] = options.map { option in
            UIAction(title: option.title, image: UIImage(systemName: option.symbol)) { _ in option.action() }
        }
        let choices = (strip ? NoodletButtons.stripChoices : NoodletButtons.allCases).map { choice in
            UIAction(title: strip ? choice.stripTitle : choice.title,
                     state: choice == (strip ? mode.stripMode : mode) ? .on : .off) { _ in mode = choice }
        }
        let placement = UIMenu(title: "Buttons", image: UIImage(systemName: "rectangle.topthird.inset.filled"),
                               options: .singleSelection, children: choices)
        button.menu = UIMenu(children: actions + [placement])
    }
}

/// Keep the game's score reachable in the middle. Only the glass groups handle swipes.
struct NoodletPlayerBar: View {
    @Binding var mode: NoodletButtons
    let close: () -> Void
    let title: String
    let options: [NoodletOption]
    var presented: (Bool) -> Void = { _ in }
    @Environment(\.floatingPlayer) private var player
    var pressed: (Bool) -> Void = { _ in }
    @Environment(\.verticalSizeClass) private var verticalSize

    private var done: some View {
        Button("Done", action: close)
            .accessibilityLabel("Done, \(title)")
            .modifier(PlayerActions())
    }

    private var tools: some View {
        HStack(spacing: 0) {
            Button("Minimize", systemImage: "arrow.down.right.and.arrow.up.left") { player?.minimize() }
                .disabled(player?.canMinimize != true)
                .opacity(player?.canMinimize == true ? 1 : 0.4)
            NoodletMoreButton(mode: $mode, options: options, presented: presented)
                .frame(width: 44, height: 44)
        }
        .labelStyle(.iconOnly)
    }

    var body: some View {
        HStack(spacing: 0) {
            done.fixedSize().modifier(BarGlass())
            Spacer(minLength: 0)
            tools.modifier(BarGlass())
        }
        .padding(.top, verticalSize == .compact ? 4 : 0)
        .font(.body.weight(.medium))
        .buttonStyle(BarButton(pressed: pressed))
        .padding(.horizontal, 8)
    }

    private struct BarGlass: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 4)
                .glassEffect(.regular, in: Capsule())
                .modifier(PlayerBarSwipe())
        }
    }

    fileprivate struct BarButton: ButtonStyle {
        let pressed: (Bool) -> Void
        var targetWidth: CGFloat = 44
        var targetHeight: CGFloat = 44

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, 5)
                .frame(minWidth: targetWidth, minHeight: targetHeight)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.45 : 1)
                .onChange(of: configuration.isPressed) { _, down in pressed(down) }
        }
    }
}

extension EnvironmentValues {
    // The console owns this value throughout the session, including while minimized.
    @Entry var openedInPlay = false
}

enum NoodletButtons: String, CaseIterable {
    case above, over, hidden

    // Read both old visible values without rewriting a person's game preference.
    static let stripChoices: [Self] = [.over, .hidden]
    var stripMode: Self { self == .hidden ? .hidden : .over }
    var stripTitle: String { self == .hidden ? "Hide Buttons" : "Show Buttons" }

    var title: String {
        switch self {
        case .above: "Above the Page"
        case .over: "Over the Page"
        case .hidden: "Hidden"
        }
    }
}

/// Both the menu and Settings use these keys. The view that launched the player keeps its
/// environment when the player is restored or moves between a local page and a Hub stream.
struct NoodletButtonPreferences: DynamicProperty {
    @AppStorage("buttonsInPlay") var play = NoodletButtons.hidden
    @AppStorage("buttonsInOtherNoodlets") var other = NoodletButtons.over
    @Environment(\.openedInPlay) private var inPlay

    var selection: Binding<NoodletButtons> { inPlay ? $play : $other }
    var stripSelection: Binding<NoodletButtons> {
        Binding(get: { other.stripMode }, set: { other = $0.stripMode })
    }
    var above: Bool { selection.wrappedValue == .above }
}

struct NoodletToolbar: ToolbarContent {
    @Binding var mode: NoodletButtons
    let close: () -> Void
    let options: [NoodletOption]
    @Environment(\.floatingPlayer) private var player

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("Done", action: close).modifier(PlayerActions()) }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Minimize", systemImage: "arrow.down.right.and.arrow.up.left") { player?.minimize() }
                .disabled(player?.canMinimize != true)
            NoodletMoreButton(mode: $mode, options: options, presented: { _ in }).frame(width: 44, height: 44)
        }
    }
}

struct NoodletBarVisibility: Equatable {
    enum Phase: Equatable {
        case visible, hint, handle
        var showsBar: Bool { self == .visible }
        var showsHandle: Bool { self == .handle || self == .hint }
    }
    var mode: NoodletButtons
    var playing, onTV, voiceOver, switchControl, keyboard: Bool
    var menuOpen = false
    var size: CGSize

    var automatic: Bool {
        mode == .hidden && !onTV && !voiceOver && !switchControl
    }

    static let delay = Duration.seconds(3)

    func phase(after elapsed: Duration, learned: Bool) -> Phase {
        guard automatic, playing, !menuOpen, !keyboard, size.width >= 320, size.height >= 88, elapsed >= Self.delay else {
            return .visible
        }
        return learned ? .handle : .hint
    }
}

struct NoodletBarHandle: View {
    let hint: Bool
    let reveal: () -> Void
    var strip = false

    var body: some View {
        Button(action: reveal) {
            HStack(spacing: 0) {
                if hint {
                    Text("Tap for buttons").font(.caption).lineLimit(1)
                        .padding(.leading, 10)
                }
                Capsule().fill(.primary.opacity(0.55))
                    .frame(width: 28, height: 4)
                    .frame(width: 44, height: 44)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background { if hint { Capsule().fill(.thinMaterial) } }
        .accessibilityLabel("Show buttons")
        .padding(.horizontal, strip ? 0 : 8)
        .padding(.top, strip ? 0 : 4)
    }
}

/// A separate row for ordinary pages. Constrain each group to its own side
/// of the camera, with an accessible icon when the Done label cannot fit.
private struct NoodletStripButtons: View {
    @Binding var mode: NoodletButtons
    let layout: NoodletStripLayout
    let title: String
    let close: () -> Void
    let minimize: (() -> Void)?
    let options: [NoodletOption]
    let pressed: (Bool) -> Void
    let presented: (Bool) -> Void
    @Environment(\.floatingPlayer) private var player

    var body: some View {
        HStack(spacing: 0) {
            Button(action: close) {
                ViewThatFits {
                    Text("Done").fixedSize()
                    Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                }
                .frame(maxWidth: 2 * layout.targetWidth - 10, maxHeight: layout.targetHeight)
            }
            .accessibilityLabel("Done, \(title)")
            .modifier(PlayerActions())
            .glassEffect(.regular, in: Capsule())
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button {
                    if let minimize { minimize() } else { player?.minimize() }
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 17, weight: .medium))
                }
                .accessibilityLabel("Minimize")
                .disabled(minimize == nil && player?.canMinimize != true)
                .opacity(minimize != nil || player?.canMinimize == true ? 1 : 0.4)
                NoodletMoreButton(mode: $mode, options: options, presented: presented, strip: true)
                    .frame(width: layout.targetWidth, height: layout.targetHeight)
            }
            .glassEffect(.regular, in: Capsule())
        }
        .font(.body.weight(.medium))
        .buttonStyle(NoodletPlayerBar.BarButton(pressed: pressed, targetWidth: layout.targetWidth, targetHeight: layout.targetHeight))
        .modifier(PlayerBarSwipe())
    }
}

struct NoodletButtonsOverlay: ViewModifier {
    @Binding var mode: NoodletButtons
    let visible, playing, onTV, controller: Bool
    let title: String
    @Binding var height: CGFloat
    let close: () -> Void
    let options: () -> [NoodletOption]
    var minimize: (() -> Void)?
    var strip = false
    @Environment(\.noodletStripBackground) private var stripBackground
    @Environment(\.noodletStripScheme) private var stripScheme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var menuOpen = false
    @AppStorage("noodletButtonsRevealed") private var learned = false
    @State private var size: CGSize = .zero
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keyboard = false
    @State private var held = false
    @State private var interaction = 0
    @State private var expired: TimerID?

    private struct TimerID: Equatable {
        var visibility: NoodletBarVisibility
        var interaction: Int
    }

    private func presented(_ open: Bool) {
        menuOpen = open
        interaction += 1
    }

    private func pressed(_ down: Bool) {
        held = down
        interaction += 1
    }

    private var bar: some View {
        NoodletPlayerBar(mode: $mode, close: close, title: title, options: options(), presented: presented, pressed: pressed)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
        .onDisappear { held = false; menuOpen = false }
    }

    private func reveal() {
        learned = true
        interaction += 1
    }

    private func reserved(_ content: Content, phase: NoodletBarVisibility.Phase, autoHide: Bool) -> some View {
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets
            let layout = NoodletStripLayout(
                width: proxy.size.width + safe.leading + safe.trailing,
                height: proxy.size.height + safe.top + safe.bottom,
                top: safe.top, leading: safe.leading, trailing: safe.trailing,
                phone: UIDevice.current.userInterfaceIdiom == .phone,
                compactPlayer: proxy.size.width < 320, largeText: dynamicType.isAccessibilitySize)
            let pageTop = layout.pageTop(autoHide: autoHide)
            // Keep a constant page rectangle while transient controls appear and disappear.
            ZStack(alignment: .top) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // On-screen controls stay above the home indicator, which the page lies under.
                    .safeAreaPadding(.bottom, safe.bottom)
                    .clipped()
                    .padding(.top, visible ? pageTop : 0)
                if visible {
                    Group {
                        if phase.showsBar {
                            NoodletStripButtons(mode: $mode, layout: layout, title: title, close: close, minimize: minimize,
                                               options: options(), pressed: pressed, presented: presented)
                                .onDisappear { held = false; menuOpen = false }
                        } else {
                            HStack(spacing: 0) {
                                Spacer(minLength: 0)
                                NoodletBarHandle(hint: false, reveal: reveal, strip: true)
                            }
                        }
                    }
                    .environment(\.colorScheme, stripScheme ?? scheme)
                    .frame(height: layout.targetHeight)
                    .padding(.top, layout.controlsTop)
                    .padding(.leading, max(0, layout.leading - safe.leading))
                    .padding(.trailing, max(0, layout.trailing - safe.trailing))
                    .frame(height: layout.height, alignment: .top)
                    .background(alignment: .top) {
                        stripBackground
                            .frame(height: phase.showsBar ? layout.height : pageTop)
                            .ignoresSafeArea(.container, edges: .horizontal)
                            .allowsHitTesting(false)
                    }
                }
            }
            // Down to the edge too: the page lies under the home indicator and insets itself, so clipping
            // it to the safe area cut off its last row.
            .ignoresSafeArea(.container, edges: .vertical)
        }
        // The page makes its own room for the keyboard, and the controls stay where they are.
        .ignoresSafeArea(.keyboard)
    }

    func body(content: Content) -> some View {
        let visibility = NoodletBarVisibility(mode: mode, playing: visible && playing, onTV: onTV,
                                           voiceOver: voiceOver, switchControl: switchControl, keyboard: keyboard, menuOpen: menuOpen, size: size)
        let timer = TimerID(visibility: visibility, interaction: interaction)
        let phase = visibility.phase(after: expired == timer ? NoodletBarVisibility.delay : .zero, learned: learned)
        let shown = phase.showsBar
        Group {
            if strip {
                reserved(content, phase: phase, autoHide: visibility.automatic)
            } else {
                content
                    .overlay(alignment: .top) {
                        if visible && mode != .above && shown { bar.transition(.opacity) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if phase.showsHandle { NoodletBarHandle(hint: phase == .hint, reveal: reveal) }
                    }
            }
        }
            .onChange(of: controller) { wasConnected, connected in
                if wasConnected && !connected { interaction += 1 }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
            .gesture(NoodletBarEdge(enabled: !shown, reveal: reveal))
            .defersSystemGestures(on: !strip && visible && visibility.automatic ? .top : [])
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                if visible && UIDevice.current.orientation.isValidInterfaceOrientation { interaction += 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in keyboard = false }
            .task(id: timer) {
                expired = nil
                guard !held, visibility.phase(after: NoodletBarVisibility.delay, learned: learned) != .visible else { return }
                do {
                    try await Task.sleep(for: NoodletBarVisibility.delay)
                    try Task.checkCancellation()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { expired = timer }
                } catch { return }
            }
    }
}

/// Let UIKit decide which touches start at the screen edge. Hold the initial touch until
/// the recognizer fails so a successful reveal cannot also click the underlying game.
private struct NoodletBarEdge: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let reveal: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let pan = UIScreenEdgePanGestureRecognizer()
        pan.isEnabled = enabled
        pan.edges = .top
        pan.delaysTouchesBegan = true
        pan.cancelsTouchesInView = true
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIScreenEdgePanGestureRecognizer, context: Context) {
        pan.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ pan: UIScreenEdgePanGestureRecognizer, context: Context) {
        if pan.state == .ended && pan.translation(in: pan.view).y > 0 { reveal() }
    }
}
