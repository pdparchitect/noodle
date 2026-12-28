// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import NoodletRuntime
import ObjectiveC
import WebKit
import XCTest

@testable import NoodleApplet

/// A noodlet that draws its own title bar hides the native buttons and acts through noodle.window.
final class WindowControlsTests: XCTestCase {
    @MainActor private func window(titlebar: String, extra: String = "") throws -> NSWindow {
        let options = try JSONDecoder().decode(
            NoodletWindowOptions.self, from: Data(#"{"titlebar":\#(titlebar)\#(extra)}"#.utf8))
        let window = WindowPresentation.make(options, size: options.size())
        WindowPresentation.apply(options, to: window, content: NSView(), size: options.size(), key: "", remember: false)
        return window
    }


    /// A real mouse hit must reach WebKit before its HTML no-drag exclusions can work.
    @MainActor func testCustomTitlebarDoesNotCoverPageControls() throws {
        for extra in ["", #","background":"translucent","cornerRadius":18"#, #","type":"preview""#] {
            let options = try JSONDecoder().decode(NoodletWindowOptions.self,
                from: Data(#"{"titlebar":"none"\#(extra)}"#.utf8))
            let size = options.size()
            let page = NSView(frame: CGRect(origin: .zero, size: size))
            let window = WindowPresentation.make(options, size: size)
            defer { window.close() }
            WindowPresentation.apply(options, to: window, content: page, size: size, key: "", remember: false)
            let root = try XCTUnwrap(window.contentView)
            root.layoutSubtreeIfNeeded()
            // Custom controls at CSS y=9...34, plus the rest of the title bar.
            for x in [20.0, 100.0, 200.0] {
                let point = CGPoint(x: x, y: root.bounds.height - 20)
                XCTAssertTrue(root.hitTest(point) === page, "native view intercepted page at \(point), \(extra)")
            }
        }
    }

    /// With the title bar hidden, the page's own buttons under it take their clicks, and the rest
    /// of that strip drags the window. A film player's Close button took clicks only on its lower half.
    @MainActor func testUnderAHiddenTitlebarButtonsTakeClicksAndTheRestDragsTheWindow() async throws {
        try await checkClicks(titlebar: "false", y: 15, bar: "30px 78px")
        try await checkClicks(titlebar: #""tall""#, y: 42, bar: "52px 98px")
    }
    @MainActor private func checkClicks(titlebar: String, y: CGFloat, bar: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let html = """
            <!doctype html><style>body{margin:0}button,div{position:absolute;top:4px;width:60px;height:40px}</style>
            <button style="left:100px" onclick="clicks.push('button')">Close</button>
            <div style="left:180px;cursor:pointer" onclick="clicks.push('pointer')">Next</div>
            <div style="left:260px;--noodle-app-region:no-drag" onclick="clicks.push('no-drag')">Pad</div>
            <script>window.clicks=[];window.downs=0;addEventListener('pointerdown',()=>downs++)</script>
            """
        let package = try NoodletPackage.install([
            "noodlet.json": Data(#"{"version":1,"title":"Bar","runtime":"html","entry":"index.html","window":{"titlebar":\#(titlebar)}}"#.utf8),
            "index.html": Data(html.utf8),
        ], to: root.appendingPathComponent("Bar.noodlet"))
        let log = root.appendingPathComponent("log.txt")
        let runner = WebRunner(package: package, dataRoot: root, log: AppletLog(url: log),
            size: CGSize(width: 480, height: 300), storeID: UUID(), rememberFrame: false)
        defer { runner.stop() }
        try await runner.start()
        let told = try await runner.evaluate("const s=getComputedStyle(document.documentElement);return ['height','inset'].map(n=>s.getPropertyValue('--noodle-titlebar-'+n)).join(' ')")
        XCTAssertEqual(told, "\"\(bar)\"")
        let content = try XCTUnwrap(runner.window.contentView)
        content.layoutSubtreeIfNeeded()
        // Out of sight the window refuses to move, and the page logs that it asked.
        func drags() -> Int {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").components(separatedBy: "Window drag failed").count - 1
        }
        var pressed = 0
        func press(x: CGFloat, y: CGFloat) async throws {
            pressed += 1
            let point = CGPoint(x: x, y: runner.window.contentRect(forFrameRect: runner.window.frame).height - y)
            let hit = try XCTUnwrap(content.superview?.hitTest(point))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: runner.window.windowNumber,
                    context: nil, eventNumber: pressed, clickCount: 1, pressure: 1))
                type == .leftMouseDown ? hit.mouseDown(with: event) : hit.mouseUp(with: event)
            }
            for _ in 0..<100 {
                if try await runner.evaluate("return downs") == String(pressed) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        for x in [130.0, 210, 290] { try await press(x: x, y: y) }
        for _ in 0..<100 where try await runner.evaluate("return clicks.length") != "3" {
            try await Task.sleep(for: .milliseconds(20))
        }
        let clicks = try await runner.evaluate("return clicks.join()")
        XCTAssertTrue(clicks.contains("button,pointer,no-drag"), clicks)
        XCTAssertEqual(drags(), 0)

        // Below the strip an empty press is the page's alone.
        try await press(x: 400, y: 100)
        XCTAssertEqual(drags(), 0)
        try await press(x: 400, y: y)
        for _ in 0..<100 where drags() == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(drags(), 1)
    }

    /// The system draws the floating window of a video in picture in picture, and the sandbox keeps
    /// an app from it unless its entitlements name it; the film then stuck in its own window.
    func testTheSandboxReachesPictureInPicture() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Support/Applet.entitlements")
        let policy = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        let services = policy["com.apple.security.temporary-exception.mach-lookup.global-name"] as? [String]
        XCTAssertEqual(services?.contains("com.apple.PIPAgent"), true)
    }

    @MainActor private func buttons(_ window: NSWindow) -> [NSButton] {
        [.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
    }

    @MainActor func testNoTitlebarHidesTheNativeButtonsButKeepsTheirActions() throws {
        let window = try window(titlebar: #""none""#)
        XCTAssertEqual(buttons(window).count, 3)
        XCTAssertTrue(buttons(window).allSatisfy(\.isHidden))
        XCTAssertTrue(window.styleMask.isSuperset(of: [.closable, .miniaturizable, .resizable]))
        XCTAssertEqual(window.titleVisibility, .hidden)
    }

    @MainActor func testAHiddenTitlebarKeepsTheNativeButtons() throws {
        let window = try window(titlebar: "false")
        XCTAssertEqual(buttons(window).count, 3)
        XCTAssertFalse(buttons(window).contains(where: \.isHidden))
    }

    /// The page is told the bar its window's buttons really are in the middle of, and the room they take.
    @MainActor func testATallTitlebarLowersTheNativeButtonsToTheMiddleOfItsBar() throws {
        let (plain, tall) = (try window(titlebar: "false"), try window(titlebar: #""tall""#))
        for (window, height, inset) in [(plain, 30.0, 78.0), (tall, 52, 98)] {
            window.layoutIfNeeded()
            let places = buttons(window).map { $0.convert($0.bounds, to: nil) }
            XCTAssertEqual(places.count, 3)
            XCTAssertFalse(buttons(window).contains(where: \.isHidden))
            for place in places { XCTAssertEqual(window.frame.height - place.midY, height / 2, accuracy: 2) }
            let (first, last) = (try XCTUnwrap(places.first), try XCTUnwrap(places.last))
            XCTAssertEqual(last.maxX + first.minX, inset, accuracy: 2, "as much room after the buttons as before them")
            XCTAssertEqual(window.contentView?.frame.size, window.frame.size, "the page runs up behind the buttons")
        }
        // An empty toolbar would cover the page in full screen.
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: tall)
        XCTAssertEqual(tall.toolbar?.isVisible, false)
        // Shown while full screen is still closing, macOS hides it again and leaves the buttons high.
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: tall)
        XCTAssertEqual(tall.toolbar?.isVisible, false)
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: tall)
        XCTAssertEqual(tall.toolbar?.isVisible, true)
    }

    @MainActor func testWindowActionsOnlyActOnScreen() throws {
        let window = try window(titlebar: #""none""#)
        for action in ["close", "minimize", "zoom", "toggleFullScreen"] {
            XCTAssertFalse(try WindowPresentation.perform(action, on: window), action)
        }
        XCTAssertThrowsError(try WindowPresentation.perform("maximize", on: window))
    }

    /// macOS rounds only titled windows, so a set radius drops the title bar and shapes the content.
    @MainActor func testSquareCornersDropTheTitleBarButKeepFocusAndActions() throws {
        let window = try window(titlebar: #""none""#, extra: #","cornerRadius":0"#)
        XCTAssertFalse(window.styleMask.contains(.titled))
        XCTAssertTrue(window.styleMask.isSuperset(of: [.closable, .miniaturizable, .resizable]))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(window.canBecomeMain)
        XCTAssertTrue(window.isOpaque)
    }

    @MainActor func testARoundedRadiusClipsTheContent() throws {
        let window = try window(titlebar: #""none""#, extra: #","cornerRadius":12"#)
        XCTAssertFalse(window.styleMask.contains(.titled))
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        let layer = try XCTUnwrap(window.contentView?.layer)
        XCTAssertEqual(layer.cornerRadius, 12)
        XCTAssertTrue(layer.masksToBounds)
    }

    @MainActor func testARoundedTranslucentWindowMasksItsMaterial() throws {
        let window = try window(titlebar: #""none""#, extra: #","cornerRadius":12,"background":"translucent""#)
        let effect = try XCTUnwrap(window.contentView?.subviews.first as? NSVisualEffectView)
        XCTAssertNotNil(effect.maskImage)
    }

    /// WebKit hands a key the page did not cancel back up to the window, where AppKit beeps. A game
    /// reading the arrow keys without preventDefault beeped on every press; the page had the key.
    @MainActor func testKeysAPageLeftUnhandledDoNotBeep() throws {
        let original = try XCTUnwrap(class_getInstanceMethod(NSResponder.self, #selector(NSResponder.noResponder(for:))))
        let recording = try XCTUnwrap(class_getInstanceMethod(NSResponder.self, #selector(NSResponder.recordingNoResponder(for:))))
        method_exchangeImplementations(original, recording)
        defer { method_exchangeImplementations(original, recording) }
        let keyDown = #selector(NSResponder.keyDown(with:))
        for extra in ["", #","cornerRadius":12"#, #","type":"preview""#] {
            let window = try window(titlebar: "true", extra: extra)
            let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            let field = NSTextView()
            window.contentView?.addSubview(page)
            window.contentView?.addSubview(field)
            unhandledKeys = 0
            XCTAssertTrue(window.makeFirstResponder(page), extra)
            window.noResponder(for: keyDown)
            XCTAssertEqual(unhandledKeys, 0, "a key the page had beeped\(extra)")

            // Anything else in the window still says when nothing took a key.
            XCTAssertTrue(window.makeFirstResponder(field), extra)
            window.noResponder(for: keyDown)
            XCTAssertEqual(unhandledKeys, 1, extra)
        }
    }
}

extension WindowControlsTests {
    /// Escape the page did not cancel comes back up as a cancel command, which AppKit answers with
    /// a beep of its own; a game paused with Escape beeped every time. The page had that key too.
    @MainActor func testCommandsAPageLeftUnhandledDoNotBeep() throws {
        let original = try XCTUnwrap(class_getInstanceMethod(NSResponder.self, #selector(NSResponder.doCommand(by:))))
        let recording = try XCTUnwrap(class_getInstanceMethod(NSResponder.self, #selector(NSResponder.recordingDoCommand(by:))))
        method_exchangeImplementations(original, recording)
        defer { method_exchangeImplementations(original, recording) }
        let cancel = #selector(NSResponder.cancelOperation(_:))
        for extra in ["", #","cornerRadius":12"#, #","type":"preview""#] {
            let window = try window(titlebar: "true", extra: extra)
            let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            let field = NSTextView()
            window.contentView?.addSubview(page)
            window.contentView?.addSubview(field)
            unhandledCommands = 0
            XCTAssertTrue(window.makeFirstResponder(page), extra)
            window.doCommand(by: cancel)
            XCTAssertEqual(unhandledCommands, 0, "a command the page had beeped\(extra)")
            // How a ⌘ shortcut the page did not use goes on to the menus, such as ⌘Q.
            window.doCommand(by: Selector(("noop:")))
            XCTAssertEqual(unhandledCommands, 1, "the menus never saw a shortcut\(extra)")
            unhandledCommands = 0

            XCTAssertTrue(window.makeFirstResponder(field), extra)
            window.doCommand(by: cancel)
            XCTAssertEqual(unhandledCommands, 1, extra)
        }
    }
}

@MainActor private var unhandledCommands = 0
@MainActor private var unhandledKeys = 0
extension NSResponder {
    /// Stands in for AppKit's handling, and its beep, of a command nothing took.
    @MainActor @objc fileprivate func recordingDoCommand(by selector: Selector) { unhandledCommands += 1 }

    /// Stands in for AppKit's beep while the test runs.
    @MainActor @objc fileprivate func recordingNoResponder(for selector: Selector) {
        if selector == #selector(NSResponder.keyDown(with:)) { unhandledKeys += 1 }
    }
}
