// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleSettingsUI
import SwiftUI

struct PointToolbarControl: NSViewRepresentable {
    let store: NoodleStore
    let conversationID: UUID

    static func permissionMessage(accessibility: Bool, recording: Bool) -> String? {
        guard !accessibility || !recording else { return nil }
        var missing = [String]()
        if !accessibility { missing.append("Accessibility") }
        if !recording { missing.append("Screen Recording") }
        return "To point at the screen, allow Noodle in System Settings → Privacy & Security → " +
            missing.joined(separator: " and ") + "."
    }

    func makeNSView(context: Context) -> PointButton {
        let button = PointButton(image: NSImage(systemSymbolName: "scope", accessibilityDescription: "Point at the screen")!,
                                 target: nil, action: #selector(DragToolbarButton.activateButton))
        button.target = button
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.symbolConfiguration = .init(pointSize: 17, weight: .bold)
        button.setAccessibilityLabel("Point at the screen")
        button.toolTip = "Point at the screen. Drag to a place or click, then click the place. Escape cancels."
        return button
    }

    func updateNSView(_ button: PointButton, context: Context) {
        button.start = { [weak store, weak button] mouseDown in
            guard let button, let store else { return }
            if let message = Self.permissionMessage(accessibility: AccessibilityAccess.status == .allowed,
                                                    recording: ScreenRecordingAccess.status == .allowed) {
                store.errorMessage = message
                if AccessibilityAccess.status == .notRequested { AccessibilityAccess.request() }
                else if ScreenRecordingAccess.status == .notRequested { ScreenRecordingAccess.request() }
                return
            }
            let pointer = ScreenPointer.shared
            guard let host = button.window else { return }
            pointer.begin(from: button, mouseDown: mouseDown) { [weak host] target, screen in
                guard let host, host.isVisible else { return }
                await pointer.comment(on: target, screen: screen, in: host, store: store, conversationID: conversationID)
            }
        }
    }
}

@MainActor final class PointButton: DragToolbarButton {}

/// Both toolbar controls start tracking before AppKit starts dragging the title bar.
@MainActor class DragToolbarButton: NSButton {
    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 28) }
    var start: ((Bool) -> Void)?

    private func acceptsPress(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, isEnabled, !isHiddenOrHasHiddenAncestor,
              var root = window.contentView else { return false }
        let point = convert(event.locationInWindow, from: nil)
        // A SwiftUI toolbar can report the whole panel as the button's visibleRect.
        guard bounds.contains(point) else { return false }
        // The toolbar is outside the content view. Test from the window frame so an
        // overlapping control or a detached toolbar copy cannot claim the press.
        while let parent = root.superview { root = parent }
        return root.hitTest(event.locationInWindow) === self
    }

    // NSToolbar starts a tracking loop before forwarding mouseDown to its
    // controls. Take the press first so Escape can cancel a drag.
    private var monitor: Any?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.acceptsPress(event), let start = self.start else { return event }
            start(true)
            return nil
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard acceptsPress(event), let start else { nextResponder?.mouseDown(with: event); return }
        start(true)
    }
    @objc func activateButton() { start?(false) }
}

struct DesktopCircleControl: NSViewRepresentable {
    let store: NoodleStore
    let conversationID: UUID

    func makeNSView(context: Context) -> DesktopCircleButton {
        let title = "Show on Desktop"
        let button = DesktopCircleButton(image: NSImage(systemSymbolName: "plus.circle", accessibilityDescription: title)!,
                                         target: nil, action: #selector(DragToolbarButton.activateButton))
        button.target = button
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.symbolConfiguration = .init(pointSize: 17, weight: .semibold)
        button.setAccessibilityLabel(title)
        button.toolTip = "Drag the bot onto your desktop or click to show it where you left it. Escape cancels."
        return button
    }

    func updateNSView(_ button: DesktopCircleButton, context: Context) {
        button.start = { [weak store, weak button] mouseDown in
            guard let store, DesktopCircles.eligible(conversationID, store: store) else { return }
            if mouseDown { button?.trackCircle(conversationID, store: store) }
            else { DesktopCircles.shared.show(conversationID) }
        }
    }
}

@MainActor final class DesktopCircleButton: DragToolbarButton {
    private var dragMonitor: Any?
    private var preview: NSPanel?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelDrag() }
    }

    private func cancelDrag() {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor); self.dragMonitor = nil }
        preview?.orderOut(nil)
        preview = nil
        highlight(false)
    }

    // Keep the ID from mouse-down even if the chat changes before the drop.
    func trackCircle(_ id: UUID, store: NoodleStore) {
        cancelDrag()
        guard let conversation = store.conversation(withID: id) else { return }
        let start = NSEvent.mouseLocation
        highlight(true)
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown, .rightMouseDown, .leftMouseDown]) {
            [weak self, weak store] event in
            guard let self, let store else { return event }
            if event.type == .keyDown && event.keyCode != 53 { return event }
            let point = NSEvent.mouseLocation
            let moved = self.preview != nil || hypot(point.x - start.x, point.y - start.y) > 4
            switch event.type {
            case .leftMouseUp:
                self.cancelDrag()
                DesktopCircles.shared.show(id, at: moved ? point : nil)
            case .leftMouseDragged:
                guard moved else { return nil }
                if self.preview == nil {
                    let panel = DesktopCirclePanel(frame: NSRect(x: 0, y: 0, width: 56, height: 56))
                    panel.ignoresMouseEvents = true
                    panel.level = .popUpMenu
                    panel.contentView = NSHostingView(rootView:
                        ConversationStatusAvatar(conversation: conversation, size: 52, dotSize: 14)
                            .environment(store).frame(width: 56, height: 56))
                    self.preview = panel
                }
                self.preview?.setFrameOrigin(NSPoint(x: point.x - 28, y: point.y - 28))
                self.preview?.orderFrontRegardless()
            default:
                self.cancelDrag()
                if event.type == .leftMouseDown { return event }
            }
            return nil
        }
    }
}

@MainActor final class ScreenPointer {
    static let shared = ScreenPointer()
    private var panels: [NSPanel] = []
    private var monitors: [Any] = []
    private var timer: Timer?
    private weak var button: NSButton?
    private var origin = CGPoint.zero
    private var pressedAt: CGPoint?
    private var previous: CGPoint?
    private var hover: Task<Void, Never>?
    private var drop: ((ScreenPoint, NSScreen) async -> Void)?
    private var capture: Task<Void, Never>?
    private let editor = AttachmentPreviewController()

    func begin(from button: NSButton, mouseDown: Bool, drop: @escaping (ScreenPoint, NSScreen) async -> Void) {
        cancel()
        guard let window = button.window else { return }
        self.button = button
        self.drop = drop
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        origin = CGPoint(x: rect.midX, y: rect.midY)
        pressedAt = mouseDown ? NSEvent.mouseLocation : nil
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            // A quick click can arrive before the next frame draws the arrow under it.
            panel.ignoresMouseEvents = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications, .fullScreenDisallowsTiling]
            panel.contentView = PointCanvas(frame: NSRect(origin: .zero, size: screen.frame.size))
            panel.setAccessibilityElement(false)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseUp, .leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .keyDown:
                if event.keyCode == 53 { self.cancel() }
                else if event.keyCode == 36 { self.finish() }
                else { return event }
            case .rightMouseDown: self.cancel()
            case .leftMouseDown: self.finish()
            case .leftMouseUp:
                guard let start = self.pressedAt else { return event }
                self.pressedAt = nil
                self.button?.highlight(false)
                let now = NSEvent.mouseLocation
                if hypot(now.x - start.x, now.y - start.y) > 4 { self.finish() }
            default: return event
            }
            return nil
        }) { monitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 { self?.cancel() }
        }) { monitors.append(global) }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.move() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        move()
    }

    func cancel() {
        capture?.cancel(); capture = nil
        editor.close()
        timer?.invalidate(); timer = nil
        monitors.forEach(NSEvent.removeMonitor); monitors.removeAll()
        panels.forEach { $0.orderOut(nil) }; panels.removeAll()
        button?.highlight(false)
        hover?.cancel(); hover = nil
        previous = nil; pressedAt = nil; drop = nil
    }

    private func destination(_ location: CGPoint) -> (NSScreen, CGFloat, CGPoint, CGRect)? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }),
              let height = NSScreen.screens.first?.frame.maxY else { return nil }
        let point = CGPoint(x: location.x, y: height - location.y)
        let frame = screen.frame
        let display = CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
        return (screen, height, point, display)
    }

    private func move() {
        let location = NSEvent.mouseLocation
        let overButton = hypot(location.x - origin.x, location.y - origin.y) < 15
        guard location != previous || hover != nil else { return }
        button?.highlight(pressedAt != nil && overButton)
        if overButton {
            previous = location
            draw(to: location, mark: nil)
            return
        }
        guard let (_, height, point, display) = destination(location) else { return }
        if location != previous {
            previous = location
            draw(to: location, mark: nil)
        }
        guard hover == nil else { return }
        let overlays = Set(panels.map { CGWindowID($0.windowNumber) })
        hover = Task {
            let target = await Task.detached(priority: .userInitiated) {
                FocusedContextReader.target(at: point, display: display, excluding: overlays)
            }.value
            guard !Task.isCancelled else { return }
            hover = nil
            guard location == previous else { previous = nil; move(); return }
            let mark = target.mark
            draw(to: location, mark: CGRect(x: mark.minX, y: height - mark.maxY, width: mark.width, height: mark.height))
        }
    }

    private func draw(to location: CGPoint, mark: CGRect?) {
        for panel in panels {
            guard let canvas = panel.contentView as? PointCanvas else { continue }
            canvas.start = panel.convertPoint(fromScreen: origin)
            canvas.end = panel.convertPoint(fromScreen: location)
            // Keep clipping to the current field while the next hit test is in flight.
            if let mark { canvas.mark = panel.convertFromScreen(mark) }
            else if canvas.mark?.contains(canvas.end) != true { canvas.mark = nil }
            canvas.needsDisplay = true
        }
    }

    private func finish() {
        let location = NSEvent.mouseLocation, action = drop
        cancel()
        guard let (screen, _, point, display) = destination(location) else { return }
        if let key = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            self?.cancel()
            return nil
        }) { monitors.append(key) }
        capture = Task {
            let target = await Task.detached(priority: .userInitiated) {
                FocusedContextReader.target(at: point, display: display, excluding: [])
            }.value
            guard !Task.isCancelled else { return }
            await action?(target, screen)
            guard !Task.isCancelled else { return }
            monitors.forEach(NSEvent.removeMonitor); monitors.removeAll()
            capture = nil
        }
    }

    fileprivate func comment(on target: ScreenPoint, screen: NSScreen, in host: NSWindow, store: NoodleStore, conversationID: UUID) async {
        guard let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let (image, source) = await WindowSnapshot.capture(target, displayID: display.uint32Value) else {
            if !Task.isCancelled { store.errorMessage = "Couldn’t capture this place. Check Screen Recording access and try again." }
            return
        }
        guard !Task.isCancelled else { return }
        let (context, fields) = await Task.detached(priority: .userInitiated) {
            FocusedContextReader.read(target, context: source)
        }.value
        guard !Task.isCancelled, host.isVisible, let height = NSScreen.screens.first?.frame.maxY else { return }
        let point = CGPoint(x: target.point.x, y: height - target.point.y)
        do {
            try store.editPoint(context, image: image, fields: fields, at: point, in: host, editor: editor, into: conversationID)
        } catch { store.errorMessage = error.localizedDescription }
    }
}

/// A quadratic with its handle on the perpendicular bisector. The bend rotates
/// with the drag, including when passing the vertical.
struct PointArc {
    let start, control, shaftEnd, tip, left, right: CGPoint
    let scale: CGFloat

    init?(from origin: CGPoint, to end: CGPoint, mark: CGRect?) {
        let dx = end.x - origin.x, dy = end.y - origin.y
        let length = hypot(dx, dy)
        guard length > 16 else { return nil }
        let bend = -0.37 / hypot(1, length / 1000)
        func point(_ t: CGFloat) -> CGPoint {
            let offset = bend * t * (1 - t)
            return CGPoint(x: origin.x + dx * t - dy * offset, y: origin.y + dy * t + dx * offset)
        }
        func derivative(_ t: CGFloat) -> CGVector {
            let slope = bend * (1 - 2 * t)
            return CGVector(dx: dx - dy * slope, dy: dy + dx * slope)
        }

        // Find the outer edge of the rounded stroke along the curve.
        var stop: CGFloat = 1
        if let mark, mark.contains(end) {
            let outline = NSBezierPath(roundedRect: mark.insetBy(dx: -1.25, dy: -1.25), xRadius: 7.25, yRadius: 7.25)
            var low: CGFloat = 0, high: CGFloat = 1
            for _ in 0..<18 {
                let mid = (low + high) / 2
                if outline.contains(point(mid)) { high = mid } else { low = mid }
            }
            stop = low
        }
        // Leave the crosshair clear and shrink both ends on short drags.
        let from = 16 / length
        guard stop > from else { return nil }
        scale = min(1, (stop - from) * length / 30)
        start = point(from)
        tip = point(stop)
        let v = derivative(stop)
        let unit = scale / hypot(v.dx, v.dy)
        let base = CGPoint(x: tip.x - 13 * unit * v.dx, y: tip.y - 13 * unit * v.dy)
        left = CGPoint(x: base.x - 6.4 * unit * v.dy, y: base.y + 6.4 * unit * v.dx)
        right = CGPoint(x: base.x + 6.4 * unit * v.dy, y: base.y - 6.4 * unit * v.dx)

        // Trim the same quadratic, overlapping the head slightly to avoid a seam.
        let to = stop - 11 * unit
        shaftEnd = point(to)
        let initial = derivative(from)
        control = CGPoint(x: start.x + initial.dx * (to - from) / 2, y: start.y + initial.dy * (to - from) / 2)
    }
}

private final class PointCanvas: NSView {
    var start = CGPoint.zero, end = CGPoint.zero
    var mark: CGRect?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        let orange = NSColor(srgbRed: 1, green: 0.49, blue: 0, alpha: 1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.36)
        shadow.shadowOffset = .init(width: 0, height: -1)
        shadow.shadowBlurRadius = 3
        shadow.set()
        if let mark {
            let path = NSBezierPath(roundedRect: mark, xRadius: 6, yRadius: 6)
            orange.withAlphaComponent(0.07).setFill(); path.fill()
            orange.setStroke(); path.lineWidth = 2.5; path.stroke()
        }
        guard let arc = PointArc(from: start, to: end, mark: mark),
              let context = NSGraphicsContext.current?.cgContext else { return }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setStrokeColor(orange.cgColor)
        context.setFillColor(orange.cgColor)
        context.setLineWidth(2.8 * arc.scale)
        context.move(to: arc.start)
        context.addQuadCurve(to: arc.shaftEnd, control: arc.control)
        context.strokePath()
        let r = 3.3 * arc.scale
        context.fillEllipse(in: CGRect(x: arc.start.x - r, y: arc.start.y - r, width: 2 * r, height: 2 * r))
        context.move(to: arc.tip)
        context.addLine(to: arc.left)
        context.addLine(to: arc.right)
        context.closePath()
        context.fillPath()
        context.endTransparencyLayer()
    }
}
