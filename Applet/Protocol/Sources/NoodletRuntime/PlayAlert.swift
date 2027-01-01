// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
import Surface

/// The same two-button question for a test session or a permission, in either player.
@MainActor public enum PlayAlert {
    /// Applet may be asking over a loading window that belongs to Noodle.
    @TaskLocal public static var display: UInt32?

    public static func ask(_ alert: NSAlert, permission: Bool = false, cancellable: Bool = false) async -> Bool {
        guard !Task.isCancelled else { return false }
        let play = NSApp.windows.compactMap { $0 as? PlayWindow }.first { $0.isVisible && $0.playing != nil }
        guard let display = display ?? play?.display else {
            guard cancellable else { return alert.runModal() == .alertFirstButtonReturn }
            // A bot can ask with no window open. A sheet on a small transparent anchor
            // leaves the main actor free for the command's deadline and for Close.
            let anchor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            anchor.isReleasedWhenClosed = false
            anchor.isOpaque = false
            anchor.backgroundColor = .clear
            anchor.hasShadow = false
            anchor.center()
            anchor.orderFront(nil)
            defer { anchor.close() }
            return await askSheet(alert, over: anchor)
        }
        let question = Question(alert, permission: permission)
        let window = alert.window
        let key = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                          object: window, queue: nil) { _ in
            MainActor.assumeIsolated { question.appeared(at: ProcessInfo.processInfo.systemUptime) }
        }
        defer { NotificationCenter.default.removeObserver(key) }
        let keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            guard window.isKeyWindow, NSApp.isActive else { return event }
            return question.handle(event) ? nil : event
        }
        defer { if let keys { NSEvent.removeMonitor(keys) } }
        let pad = HardwareGamepad()
        pad.menu = { input in
            guard window.isKeyWindow, NSApp.isActive else { return }
            // A and B arrive only on a new down edge. The pad never repeats directions here.
            question.press(input, at: ProcessInfo.processInfo.systemUptime)
        }
        pad.attach(Gamepad(), in: window) { _ in }
        defer { pad.detach() }
        // AppKit always puts a standalone modal alert below Play. A sheet follows
        // its parent instead, including when the loading screen is in the other app.
        let parent: NSWindow
        if let play, play.display == display {
            parent = play
        } else {
            let chosen = NSScreen.screens.first {
                ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == display
            }
            guard let screen = chosen ?? NSScreen.main else { return false }
            parent = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            parent.isReleasedWhenClosed = false
            parent.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            parent.level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
            parent.isOpaque = false
            parent.backgroundColor = .black.withAlphaComponent(0.2)
            parent.orderFront(nil)
        }
        defer { if parent !== play { parent.close() } }
        return await askSheet(alert, over: parent)
    }

    private static func askSheet(_ alert: NSAlert, over parent: NSWindow) async -> Bool {
        guard !Task.isCancelled else { return false }
        let window = alert.window
        let response = await withTaskCancellationHandler {
            await alert.beginSheetModal(for: parent)
        } onCancel: {
            Task { @MainActor in
                window.sheetParent?.endSheet(window, returnCode: .cancel)
            }
        }
        return response == .alertFirstButtonReturn && !Task.isCancelled
    }

    /// A second tap on the launch button must never give a game a permission.
    /// Keep the guard closed until the sheet itself takes the keyboard.
    @MainActor final class Question {
        private let alert: NSAlert
        private var ready = TimeInterval.infinity
        private var selected: Int

        init(_ alert: NSAlert, permission: Bool) {
            self.alert = alert
            selected = permission ? 1 : 0
        }

        func appeared(at time: TimeInterval) {
            ready = time + 1
            highlight()
        }

        private func highlight() {
            for (index, button) in alert.buttons.enumerated() {
                button.keyEquivalent = index == selected ? "\r" : ""
            }
        }

        /// Use the time of the actual press, even if the main queue was busy.
        func handle(_ event: NSEvent) -> Bool {
            guard event.type == .keyDown, !event.isARepeat, event.timestamp >= ready else { return true }
            guard !event.modifierFlags.contains(.command) else { return false }
            let input: HardwareGamepad.MenuInput
            switch event.keyCode {
            case 123: input = .left
            case 124: input = .right
            case 36, 76, 49: input = .choose
            case 53: input = .back
            default: return false
            }
            press(input, at: event.timestamp)
            return true
        }

        func press(_ input: HardwareGamepad.MenuInput, at time: TimeInterval) {
            guard time >= ready, alert.buttons.count == 2 else { return }
            switch input {
            case .left, .right:
                let positions = alert.buttons.map { $0.convert($0.bounds, to: nil).midX }
                let firstOnLeft = positions[0] < positions[1]
                selected = (input == .left) == firstOnLeft ? 0 : 1
                highlight()
            case .back, .choose:
                ready = .infinity
                alert.buttons[input == .back ? 1 : selected].performClick(nil)
            default: break
            }
        }
    }
}
#endif
