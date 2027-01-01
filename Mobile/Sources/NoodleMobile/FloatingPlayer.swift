// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftUI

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

    var body: some View {
        ZStack(alignment: .topLeading) {
            Button(action: restore) { Color.clear.contentShape(Rectangle()) }
                .accessibilityLabel("Expand \(title)")
                .accessibilityAction(named: "Move to Top Left") { move(.init(left: true)) }
                .accessibilityAction(named: "Move to Top Right") { move(.init()) }
                .accessibilityAction(named: "Move to Bottom Left") { move(.init(left: true, top: false)) }
                .accessibilityAction(named: "Move to Bottom Right") { move(.init(top: false)) }
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(.black.opacity(0.7), in: .circle)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Close \(title)")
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
    @ViewBuilder let content: () -> Content
    @State private var corner = FloatingCorner()
    @GestureState private var drag = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let viewport = small ? (nativeSize ?? size) : size
        let frame = small ? corner.frame(for: viewport, in: area, drag: drag, typing: typing) : CGRect(origin: .zero, size: size)
        let scale = min(frame.width / max(viewport.width, 1), frame.height / max(viewport.height, 1))
        let needsTab = small && frame.isEmpty
        let tab = small && (corner.tucked || needsTab)
        let target = tab ? corner.tabFrame(for: frame, in: area, size: size) : frame
        content()
            .frame(width: viewport.width, height: viewport.height)
            .scaleEffect(scale)
            .allowsHitTesting(!small)
            .accessibilityHidden(small)
            .frame(width: frame.width, height: frame.height)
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
                    FloatingButtons(title: title, restore: restore, close: close, move: { corner = $0 })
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
    weak var page: UIView?
    var separate = false
    var stopSystemPicture: (() -> Void)?
    var systemPicture: Bool { stopSystemPicture != nil }
    var visible: Bool { active != nil && !separate && !systemPicture }
    var coversChat: Bool { visible && !small }

    func open(_ hub: AnyObject?, _ item: LiveItem?, @ViewBuilder view: () -> some View) {
        let owner = hub.map(ObjectIdentifier.init)
        if let active, active.source == item?.id, active.hub == owner {
            // The system can finish dismissing PiP after we have already reopened the stream.
            stopSystemPicture?()
            stopSystemPicture = nil
            separate = false
            restore()
            return
        }
        pending = Session(hub: owner, source: item?.id, title: item?.title ?? "Play", view: AnyView(view()))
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
        active = nil
        pending = nil
        queued = nil
        small = false
        separate = false
        onTV = false
        stopSystemPicture = nil
        page = nil
        picture = nil
    }

    func keepJoined(_ hubs: [ObjectIdentifier]) {
        if let hub = queued?.hub, !hubs.contains(hub) { queued = nil }
        if let hub = pending?.hub, !hubs.contains(hub) { pending = nil }
        if let hub = active?.hub, !hubs.contains(hub) { close() }
    }

    var canMinimize: Bool {
        coversChat && active?.source != nil && !onTV
    }

    func minimize() {
        guard canMinimize else { return }
        endEditing()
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
                                      nativeSize: viewport) {
                            active.view
                                .environment(\.floatingSession, active.id)
                                .environment(\.closeNoodlet, player.close)
                                .accessibilityElement(children: .contain)
                                .modifier(PlayerActions())
                                .gesture(NavigationBarSwipe(player: player))
                                .defersSystemGestures(on: player.canMinimize ? .top : [])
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

struct PlayerWindowButton: View {
    @Environment(\.floatingPlayer) private var player
    @Environment(\.floatingSession) private var id
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var windows
    @Environment(FloatingWindow.self) private var window

    var body: some View {
        if windows, let player, let id, player.active?.id == id, player.canMinimize, player.page != nil {
            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                window.player = player
                openWindow(id: "noodlet", value: id)
            }
            .help("Open in New Window")
        }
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

    var body: some View {
        Group {
            if let player = window.player, id == player.active?.id, let page = player.page {
                MovableView(view: page)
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
