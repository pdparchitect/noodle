// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
import Surface

/// The same two-button question for a test session or a permission, in either player.
@MainActor public enum PlayAlert {
    /// Applet may be asking over a loading window that belongs to Noodle.
    @TaskLocal public static var display: UInt32?

    public static func ask(_ alert: NSAlert) async -> Bool {
        guard !Task.isCancelled else { return false }
        let play = NSApp.windows.compactMap { $0 as? PlayWindow }.first { $0.isVisible && $0.playing != nil }
        guard let display = display ?? play?.display else { return alert.runModal() == .alertFirstButtonReturn }
        let pad = HardwareGamepad()
        let window = alert.window
        pad.menu = { [weak alert] input in
            guard let alert, alert.window.isKeyWindow, NSApp.isActive else { return }
            answer(input, in: alert)
        }
        pad.attach(Gamepad(), in: window) { _ in }
        defer { pad.detach() }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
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
        let response = await alert.beginSheetModal(for: parent)
        return response == .alertFirstButtonReturn && !Task.isCancelled
    }

    static func answer(_ input: HardwareGamepad.MenuInput, in alert: NSAlert) {
        switch input {
        case .choose: alert.buttons.first?.performClick(nil)
        case .back: alert.buttons.last?.performClick(nil)
        default: break
        }
    }
}
#endif
