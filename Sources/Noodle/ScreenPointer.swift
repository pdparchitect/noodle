// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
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
                                 target: nil, action: #selector(PointButton.beginPointing))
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

@MainActor final class PointButton: NSButton {
    var start: ((Bool) -> Void)?
    // NSToolbar starts a tracking loop before forwarding mouseDown to its
    // controls. Take the press first so Escape can cancel a drag.
    private var monitor: Any?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window, self.isEnabled,
                  !self.isHiddenOrHasHiddenAncestor,
                  self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            self.start?(true)
            return nil
        }
    }
    override func mouseDown(with event: NSEvent) { start?(true) }
    @objc func beginPointing() { start?(false) }
    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 28) }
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
            canvas.mark = mark.map { panel.convertFromScreen($0) }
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

private final class PointCanvas: NSView {
    var start = CGPoint.zero, end = CGPoint.zero
    var mark: CGRect?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func draw(_ dirtyRect: NSRect) {
        let orange = NSColor(srgbRed: 1, green: 0.49, blue: 0, alpha: 1)
        if let mark {
            let path = NSBezierPath(roundedRect: mark, xRadius: 6, yRadius: 6)
            orange.withAlphaComponent(0.09).setFill(); path.fill()
            NSColor.white.withAlphaComponent(0.9).setStroke(); path.lineWidth = 5; path.stroke()
            orange.setStroke(); path.lineWidth = 3; path.stroke()
        }
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance > 24 else { return }
        let control = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + min(80, distance / 6))
        let angle = atan2(end.y - control.y, end.x - control.x)
        let arrow = NSBezierPath()
        // Leave the crosshair clear while the arrow is visible.
        let direction = atan2(control.y - start.y, control.x - start.x)
        arrow.move(to: CGPoint(x: start.x + 14 * cos(direction), y: start.y + 14 * sin(direction)))
        arrow.curve(to: end, controlPoint1: control, controlPoint2: control)
        for offset in [-0.45, 0.45] {
            arrow.move(to: end)
            arrow.line(to: CGPoint(x: end.x - 15 * cos(angle + offset), y: end.y - 15 * sin(angle + offset)))
        }
        arrow.lineCapStyle = .round
        NSColor.white.withAlphaComponent(0.9).setStroke(); arrow.lineWidth = 5; arrow.stroke()
        orange.setStroke(); arrow.lineWidth = 3; arrow.stroke()
    }
}
