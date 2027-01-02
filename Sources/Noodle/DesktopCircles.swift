// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleCore
import NoodleRuntime
import NoodleRuntimeSettings
import Observation
import SwiftUI

/// Save the centre within the usable part of each display. Disconnecting a display
/// only changes where the circle is drawn, so plugging it back in puts it back.
struct CirclePlacement: Codable, Equatable {
    static let side: CGFloat = 64
    static let closeTarget = CGRect(x: 0, y: 0, width: 24, height: 24)
    var shown = true
    private var home = ""
    private var last = CGPoint.zero
    private var positions: [String: CGPoint] = [:]

    struct Display {
        let id: String
        let visible: CGRect

        func clamp(_ point: CGPoint) -> CGPoint {
            let space = visible.insetBy(dx: CirclePlacement.side / 2, dy: CirclePlacement.side / 2)
            return CGPoint(x: min(max(point.x, space.minX), space.maxX),
                           y: min(max(point.y, space.minY), space.maxY))
        }

        private func free(_ point: CGPoint, avoiding others: [CGPoint]) -> Bool {
            !others.contains { abs($0.x - point.x) < side && abs($0.y - point.y) < side }
        }

        /// Append below the last circle. Reuse gaps once a column reaches the bottom.
        func pickerPosition(avoiding others: [CGPoint]) -> CGPoint {
            let space = visible.insetBy(dx: side / 2, dy: side / 2)
            let step = side + 8
            for x in stride(from: space.maxX, through: space.minX, by: -step) {
                let last = others.filter { abs($0.x - x) < 1 && visible.contains($0) }.map(\.y).min()
                var gap: CGPoint?
                for y in stride(from: space.maxY, through: space.minY, by: -step) {
                    let point = CGPoint(x: x, y: y)
                    guard free(point, avoiding: others) else { continue }
                    if y < (last ?? .infinity) { return point }
                    if gap == nil { gap = point }
                }
                if let gap { return gap }
            }
            return available(near: CGPoint(x: space.maxX, y: space.maxY), avoiding: others)
        }

        /// Several circles can be clamped to the same edge after a display change.
        func available(near point: CGPoint, avoiding others: [CGPoint]) -> CGPoint {
            let center = clamp(point)
            if free(center, avoiding: others) { return center }
            var result = center
            var best = CGFloat.infinity
            for x in stride(from: visible.minX + side / 2, through: visible.maxX - side / 2, by: side) {
                for y in stride(from: visible.minY + side / 2, through: visible.maxY - side / 2, by: side) {
                    let point = CGPoint(x: x, y: y)
                    let distance = hypot(x - center.x, y - center.y)
                    if distance < best && free(point, avoiding: others) { result = point; best = distance }
                }
            }
            return result
        }

        func distance(to point: CGPoint) -> CGFloat {
            let center = clamp(point)
            return hypot(point.x - center.x, point.y - center.y)
        }
    }

    mutating func put(_ point: CGPoint, on display: Display) {
        home = display.id
        last = display.clamp(point)
        let visible = display.visible
        positions[home] = CGPoint(x: (last.x - visible.minX) / visible.width, y: (last.y - visible.minY) / visible.height)
    }

    func center(on displays: [Display], avoiding others: [CGPoint] = []) -> CGPoint? {
        guard let display = displays.first(where: { $0.id == home })
                ?? displays.min(by: { $0.distance(to: last) < $1.distance(to: last) }) else { return nil }
        let target = positions[display.id].map {
            CGPoint(x: display.visible.minX + $0.x * display.visible.width,
                    y: display.visible.minY + $0.y * display.visible.height)
        } ?? last
        return display.available(near: target, avoiding: others)
    }

    /// Reserve the places on connected screens before finding room for the rest.
    static func centers(for places: [UUID: Self], on displays: [Display]) -> [UUID: CGPoint] {
        let connected = Set(displays.map(\.id))
        var centers: [UUID: CGPoint] = [:]
        let ids = places.keys.sorted { $0.uuidString < $1.uuidString }
        for atHome in [true, false] {
            for id in ids {
                guard let place = places[id], place.shown, connected.contains(place.home) == atHome else { continue }
                centers[id] = place.center(on: displays, avoiding: Array(centers.values))
            }
        }
        return centers
    }
}

/// A circle belongs to a local conversation ID, including when a Hub relays the conversation.
/// Its lifetime is independent of any chat windows or the main window.
@MainActor @Observable final class DesktopCircles: NSObject {
    static let shared = DesktopCircles()
    static let key = "Noodle.desktopCircles.v1"
    private let defaults: UserDefaults
    private weak var store: NoodleStore?
    private var places: [UUID: CirclePlacement]
    private var circles: [UUID: DesktopCircle] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        places = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([UUID: CirclePlacement].self, from: $0) } ?? [:]
        super.init()
    }

    static func eligible(_ id: UUID, store: NoodleStore) -> Bool {
        guard let chat = store.conversation(withID: id), chat.kind == .direct, chat.isShownHere,
              chat.participantIDs.count == 1, let bot = store.participants(for: chat).first else { return false }
        return bot.archivedAt == nil && !bot.isSuspendedIndefinitely
    }

    func install(store: NoodleStore) {
        guard self.store == nil else { return }
        self.store = store
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        reconcile()
    }

    private func reconcile() {
        guard let store else { return }
        let ready = withObservationTracking {
            _ = store.agents
            _ = store.conversations
            return store.storageReady
        } onChange: { [weak self] in
            Task { @MainActor in self?.reconcile() }
        }
        guard ready else { return }
        for id in places.keys where isShown(id) {
            if Self.eligible(id, store: store) {
                if circles[id] == nil { show(id) }
            } else {
                dismiss(id)
            }
        }
    }

    private var displays: [CirclePlacement.Display] {
        NSScreen.screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let uuid = number.flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            let id = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? screen.localizedName
            return CirclePlacement.Display(id: id, visible: screen.visibleFrame)
        }
    }

    @objc private func screensChanged() {
        for (id, center) in CirclePlacement.centers(for: places, on: displays) {
            circles[id]?.move(to: center)
        }
    }

    func isShown(_ id: UUID) -> Bool { places[id]?.shown == true }

    func showFromPicker(_ id: UUID) {
        let pointer = NSEvent.mouseLocation
        guard places[id] == nil, let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }),
              let display = displays.first(where: { $0.visible == screen.visibleFrame }) else {
            show(id)
            return
        }
        let others = circles.values.map { CGPoint(x: $0.panel.frame.midX, y: $0.panel.frame.midY) }
        show(id, at: display.pickerPosition(avoiding: others))
    }

    func show(_ id: UUID, at point: CGPoint? = nil) {
        guard let store, Self.eligible(id, store: store) else { return }
        let screens = displays
        var place = places[id] ?? CirclePlacement()
        if point != nil || places[id] == nil {
            let target = point ?? NSEvent.mouseLocation
            guard let display = screens.min(by: { $0.distance(to: target) < $1.distance(to: target) }) else { return }
            let others = circles.filter { $0.key != id }.values.map { CGPoint(x: $0.panel.frame.midX, y: $0.panel.frame.midY) }
            place.put(display.available(near: target, avoiding: others), on: display)
        }
        guard !screens.isEmpty else { return }
        place.shown = true
        if places[id] != place { places[id] = place; save() }
        let circle = circles[id] ?? DesktopCircle(id: id, store: store, owner: self)
        circles[id] = circle
        for (otherID, center) in CirclePlacement.centers(for: places, on: screens) {
            guard let other = circles[otherID] else { continue }
            if otherID == id || other.panel.frame.midX != center.x || other.panel.frame.midY != center.y {
                other.move(to: center)
            }
        }
        circle.panel.orderFrontRegardless()
    }

    func dismiss(_ id: UUID) {
        circles.removeValue(forKey: id)?.close()
        places[id]?.shown = false
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(places) { defaults.set(data, forKey: Self.key) }
    }
}

/// The picture and the peek cannot take focus. Only an explicit click to type
/// makes the second panel key, without activating the app's other windows.
final class DesktopCirclePanel: NSPanel {
    var typing = false
    var finished: (() -> Void)?
    override var canBecomeKey: Bool { typing }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect = .zero) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
    }

    override func resignKey() {
        super.resignKey()
        if typing { finished?() }
    }

    override func cancelOperation(_ sender: Any?) { finished?() }
}

@MainActor @Observable final class DesktopCircle {
    let id: UUID
    let store: NoodleStore
    private weak var owner: DesktopCircles?
    let panel = DesktopCirclePanel()
    private let detail = DesktopCirclePanel()
    private(set) var hovering = false
    private(set) var composing = false
    var draft = ""
    var problem: String?

    init(id: UUID, store: NoodleStore, owner: DesktopCircles) {
        self.id = id
        self.store = store
        self.owner = owner
        panel.contentView = DesktopCircleHost(rootView: DesktopCircleFace(circle: self))
        detail.finished = { [weak self] in self?.hide() }
    }

    func move(to center: CGPoint) {
        hide()
        let size = CirclePlacement.side
        panel.setFrame(CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size), display: true)
    }

    func close() {
        hide()
        panel.orderOut(nil)
        panel.contentView = nil
    }

    func dismiss() { owner?.dismiss(id) }

    func click(at point: CGPoint) {
        // A fast first click can arrive before SwiftUI has drawn the hover mark.
        if CirclePlacement.closeTarget.contains(point) { dismiss() }
        else { present(typing: true) }
    }

    func openChat() {
        hide()
        guard DesktopCircles.eligible(id, store: store) else { return }
        store.conversationWindows.present(id)
    }

    func hover(_ inside: Bool) {
        hovering = inside
        guard !composing else { return }
        if inside { present(typing: false) } else { hide() }
    }

    func hide() {
        detail.typing = false
        composing = false
        detail.orderOut(nil)
        detail.contentView = nil
    }

    func present(typing: Bool) {
        guard DesktopCircles.eligible(id, store: store), let visible = panel.screen?.visibleFrame else { return }
        composing = typing
        detail.typing = typing
        detail.ignoresMouseEvents = !typing
        let size = CGSize(width: typing ? 310 : 252, height: typing ? 144 : 74)
        let hosting = NSHostingView(rootView: DesktopCircleDetail(circle: self, typing: typing).frame(width: size.width, height: size.height))
        detail.contentView = hosting
        let frame = panel.frame
        let x = frame.minX - size.width >= visible.minX ? frame.minX - size.width : frame.maxX
        let y = min(max(frame.midY - size.height / 2, visible.minY), visible.maxY - size.height)
        detail.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        if typing { detail.makeKeyAndOrderFront(nil) } else { detail.orderFrontRegardless() }
    }

    func place(at point: CGPoint) { owner?.show(id, at: point) }

    func send() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard DesktopCircles.eligible(id, store: store), let chat = store.conversation(withID: id) else { dismiss(); return }
        if let reason = store.composerUnavailableReason(for: chat) { problem = reason; return }
        do {
            try store.sendCommand(draft, to: id)
            draft = ""
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

/// Hover must work over another app, and the first click belongs to the circle.
private final class DesktopCircleHost: NSHostingView<DesktopCircleFace> {
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        area = tracking
    }

    override func mouseEntered(with event: NSEvent) { rootView.circle.hover(true) }
    override func mouseExited(with event: NSEvent) { rootView.circle.hover(false) }
}

private struct DesktopCircleFace: View {
    let circle: DesktopCircle
    @State private var moving = false

    var body: some View {
        let store = circle.store
        if let chat = store.conversation(withID: circle.id) {
            let bots = store.participants(for: chat)
            let mark = badge(chat, bots: bots)
            let title = store.title(for: chat)
            let unread = store.hasUnreadMessages(in: chat)
            let close = circle.hovering || circle.composing
            ZStack {
                ConversationAvatar(participants: bots, isGroup: false, size: 48)
                    .padding(3).background(.white, in: Circle())
                    .overlay(Circle().stroke(mark.color, lineWidth: 3))
                    .padding(2).background(.white, in: Circle())
                symbol(mark.image, color: mark.color).offset(x: 20, y: 20)
                if unread && !close {
                    UnreadDot(isMuted: store.isMuted(circle.id), size: 13, ringed: true).offset(x: -21, y: -21)
                }
            }
            .frame(width: CirclePlacement.side, height: CirclePlacement.side)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard moving || hypot(value.translation.width, value.translation.height) > 3 else { return }
                moving = true
                let pointer = NSEvent.mouseLocation
                circle.move(to: CGPoint(x: pointer.x + CirclePlacement.side / 2 - value.startLocation.x,
                                        y: pointer.y - CirclePlacement.side / 2 + value.startLocation.y))
            }.onEnded { value in
                if moving {
                    moving = false
                    circle.place(at: CGPoint(x: circle.panel.frame.midX, y: circle.panel.frame.midY))
                } else {
                    circle.click(at: value.startLocation)
                }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue([mark.status, unread ? "Unread" : nil].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { circle.present(typing: true) }
            .accessibilityAction(named: "Open chat") { circle.openChat() }
            .accessibilityAction(named: "Move to pointer") { circle.place(at: NSEvent.mouseLocation) }
            .accessibilityAction(named: "Remove from desktop") { circle.dismiss() }
            .overlay(alignment: .topLeading) {
                if close {
                    symbol("xmark", color: .black.opacity(0.8))
                        .frame(width: CirclePlacement.closeTarget.width, height: CirclePlacement.closeTarget.height)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name).font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white).frame(width: 19, height: 19)
            .background(color, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 1.5))
    }

    private func badge(_ chat: BotConversation, bots: [AgentRecord]) -> (image: String, color: Color, status: String) {
        let store = circle.store
        if store.approvals.pending(bots).contains(where: { $0.approval.conversationID == nil || $0.approval.conversationID == chat.id }) {
            return ("questionmark", .orange, "Needs your answer")
        }
        if let pause = store.pauseSummary(for: chat) { return ("pause.fill", .gray, pause) }
        switch store.runtimeStatus(for: chat) {
        case .working: return ("ellipsis", .purple, "Working")
        case .failed: return ("exclamationmark", .red, "Needs attention")
        case .idle: return ("pause.fill", .gray, "Idle")
        case .ready: return ("checkmark", .green, "Ready")
        }
    }
}

private struct DesktopCircleDetail: View {
    @Bindable var circle: DesktopCircle
    let typing: Bool
    @FocusState private var focused: Bool

    var body: some View {
        let store = circle.store
        if let chat = store.conversation(withID: circle.id) {
            let title = store.title(for: chat)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    if typing {
                        Button(action: circle.openChat) { Label("Open chat", systemImage: "arrow.up.right") }
                            .buttonStyle(.link).controlSize(.small)
                    }
                }
                Text(typing ? circle.problem ?? store.preview(for: chat) : store.preview(for: chat))
                    .lineLimit(typing ? 2 : 1).frame(maxWidth: .infinity, alignment: .leading)
                if typing {
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        TextField("Message \(title)", text: $circle.draft)
                            .textFieldStyle(.plain).focused($focused)
                            .onSubmit(send).onExitCommand { circle.hide() }
                            .onAppear { focused = true }
                        ComposerSendButton(canSend: !circle.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                           width: 28, height: 28, help: "Send", send: send)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 9)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.3)))
                }
            }
            .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .opacity(typing ? 1 : 0.9)
        }
    }

    private func send() {
        circle.send()
        focused = true
    }
}
