// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import XCTest

@testable import NoodleApplet
@testable import NoodletRuntime

/// A noodlet that declares a mini size turns its own window into a small floating one and back,
/// without reloading, and comes back exactly as its manifest made it.
final class MiniTests: XCTestCase {
    @MainActor private func makeRunner(window: String, remember: Bool = false) throws -> WebRunner {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = #"{"version":1,"title":"Player","runtime":"html","entry":"index.html","window":\#(window)}"#
        let html = "<title>Player</title><script>window.changes=[];addEventListener('minichange',e=>changes.push(e.detail.mini+':'+document.documentElement.hasAttribute('data-mini')))</script>"
        let package = try NoodletPackage.install([
            "noodlet.json": Data(manifest.utf8), "index.html": Data(html.utf8),
        ], to: root.appendingPathComponent("Player.noodlet"))
        let runner = WebRunner(
            package: package, dataRoot: root, log: AppletLog(url: root.appendingPathComponent("log.txt")),
            size: CGSize(width: 700, height: 500), storeID: UUID(), rememberFrame: remember)
        addTeardownBlock {
            await MainActor.run {
                runner.stop()
                for name in ["Noodlet.\(package.key)", "Noodlet.\(package.key).mini"] { NSWindow.removeFrame(usingName: name) }
            }
            try? FileManager.default.removeItem(at: root)
        }
        return runner
    }
    @MainActor private func contentSize(_ window: NSWindow) -> CGSize { window.contentRect(forFrameRect: window.frame).size }

    @MainActor func testMiniFloatsAtItsSizeAndExpandingPutsEverythingBack() throws {
        for shape in ["", #","titlebar":false"#, #","titlebar":"tall""#, #","titlebar":"none""#, #","titlebar":"none","cornerRadius":12"#,
                      #","resizable":false,"minWidth":600,"minHeight":400"#] {
            let runner = try makeRunner(window: #"{"mini":{"width":320,"height":240}\#(shape)}"#)
            let window = runner.window
            window.makeFirstResponder(runner.web)
            let before = (window.frame, window.styleMask, window.level, window.collectionBehavior, window.contentMinSize,
                          window.titleVisibility, window.titlebarAppearsTransparent, window.toolbar)
            let hidden = window.standardWindowButton(.closeButton)?.isHidden
            XCTAssertTrue(runner.mini.available, shape)

            XCTAssertTrue(runner.mini.shrink(), shape)
            XCTAssertTrue(runner.mini.isMini, shape)
            XCTAssertEqual(contentSize(window), CGSize(width: 320, height: 240), shape)
            XCTAssertEqual(window.level, .floating, shape)
            XCTAssertNil(window.toolbar, shape)
            XCTAssertTrue(window.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]), shape)
            XCTAssertNotEqual(window.standardWindowButton(.closeButton)?.isHidden, false, shape)
            XCTAssertTrue(window.firstResponder === runner.web, "the keyboard left the page\(shape)")
            XCTAssertFalse(runner.mini.shrink(), "already mini\(shape)")

            XCTAssertTrue(runner.mini.expand(), shape)
            XCTAssertFalse(runner.mini.isMini, shape)
            XCTAssertEqual(window.frame, before.0, shape)
            XCTAssertEqual(window.styleMask, before.1, shape)
            XCTAssertEqual(window.level, before.2, shape)
            XCTAssertEqual(window.collectionBehavior, before.3, shape)
            XCTAssertEqual(window.contentMinSize, before.4, shape)
            XCTAssertEqual(window.titleVisibility, before.5, shape)
            XCTAssertEqual(window.titlebarAppearsTransparent, before.6, shape)
            XCTAssertTrue(window.toolbar === before.7, shape)
            XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden, hidden, shape)
            XCTAssertTrue(window.firstResponder === runner.web, shape)
            XCTAssertFalse(runner.mini.expand(), "already expanded\(shape)")
        }
    }

    @MainActor func testOnlyANoodletThatDeclaresAMiniSizeHasOne() async throws {
        let runner = try makeRunner(window: "{}")
        XCTAssertFalse(runner.mini.available)
        XCTAssertFalse(runner.mini.shrink())
        let (_, error) = await runner.handleBridge(operation: "window", body: ["action": "mini"])
        XCTAssertEqual(error, "Declare window.mini in noodlet.json first.")
    }

    /// The mini window keeps its own place, and never becomes the size the noodlet next opens at.
    @MainActor func testEachSizeRemembersItsOwnPlace() throws {
        let runner = try makeRunner(window: #"{"rememberFrame":true,"mini":{"width":320,"height":240}}"#, remember: true)
        let window = runner.window
        let screen = try XCTUnwrap(NSScreen.screens.first).visibleFrame
        window.setFrameOrigin(CGPoint(x: screen.minX + 60, y: screen.minY + 60))
        let normal = window.frame
        XCTAssertTrue(runner.mini.shrink())
        XCTAssertEqual(runner.mini.normalFrame, normal)
        let moved = CGRect(origin: CGPoint(x: screen.minX + 200, y: screen.minY + 120), size: window.frame.size)
        window.setFrame(moved, display: false)
        XCTAssertTrue(runner.mini.expand())
        XCTAssertEqual(window.frame, normal)
        XCTAssertEqual(window.frameAutosaveName, "Noodlet.\(runner.package.key)")
        XCTAssertTrue(runner.mini.shrink())
        XCTAssertEqual(window.frame, moved)
    }

    @MainActor func testPlayingOnATVLeavesMiniFirst() throws {
        let runner = try makeRunner(window: #"{"mini":{"width":320,"height":240}}"#)
        let frame = runner.window.frame
        XCTAssertTrue(runner.mini.shrink())
        runner.mini.expand()
        XCTAssertEqual(runner.window.frame, frame)
    }

    /// The controls that lead back appear under the pointer and otherwise leave the page its clicks.
    @MainActor func testTheControlsTakeOnlyTheirOwnClicks() throws {
        let runner = try makeRunner(window: #"{"titlebar":"none","mini":{"width":320,"height":240}}"#)
        XCTAssertTrue(runner.mini.shrink())
        let content = try XCTUnwrap(runner.window.contentView)
        content.layoutSubtreeIfNeeded()
        let controls = try XCTUnwrap(content.subviews.first { $0 is NoodletMiniControls } as? NoodletMiniControls)
        XCTAssertEqual(controls.frame.size, content.bounds.size)
        let button = controls.convert(CGPoint(x: controls.buttons.frame.midX, y: controls.buttons.frame.midY), to: content.superview)
        XCTAssertGreaterThan(controls.buttons.frame.width, 40)
        XCTAssertFalse(content.superview?.hitTest(button)?.isDescendant(of: controls) == true, "hidden controls took a click")
        controls.shown = true
        XCTAssertTrue(content.superview?.hitTest(button)?.isDescendant(of: controls) == true)
        let middle = controls.convert(CGPoint(x: 160, y: 120), to: content.superview)
        XCTAssertFalse(content.superview?.hitTest(middle)?.isDescendant(of: controls) == true)
        XCTAssertTrue(runner.mini.expand())
        XCTAssertFalse(content.subviews.contains { $0 is NoodletMiniControls })
    }

    @MainActor func testThePageIsToldAndCanDragItsMiniWindow() async throws {
        let runner = try makeRunner(window: #"{"mini":{"width":320,"height":240}}"#)
        try await runner.load()
        XCTAssertTrue(runner.mini.shrink())
        try await expect("true:true", from: runner)
        let strip = try await runner.evaluate("return window.__noodletDragStrip")
        XCTAssertEqual(strip, "30")
        XCTAssertTrue(runner.mini.expand())
        try await expect("true:true,false:false", from: runner)
        let after = try await runner.evaluate("return window.__noodletDragStrip")
        XCTAssertEqual(after, "0")
        // Out of sight, the page's own request does nothing.
        let (value, error) = await runner.handleBridge(operation: "window", body: ["action": "mini"])
        XCTAssertNil(error)
        XCTAssertEqual(value as? Bool, false)
    }
    @MainActor private func expect(_ changes: String, from runner: WebRunner) async throws {
        var seen = ""
        for _ in 0..<150 {
            seen = try await runner.evaluate("return changes.join()")
            if seen.contains(changes) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("the page saw \(seen)")
    }

    func testAMiniSizeStaysWithinTheWindowBounds() throws {
        let decode = { (text: String) in try JSONDecoder().decode(NoodletWindowOptions.self, from: Data(text.utf8)) }
        let options = try decode(#"{"minWidth":600,"mini":{"width":320,"height":180}}"#)
        XCTAssertNoThrow(try options.validate())
        XCTAssertEqual(try decode(String(decoding: JSONEncoder().encode(options), as: UTF8.self)), options)
        XCTAssertThrowsError(try decode(#"{"mini":{"width":100,"height":180}}"#).validate())
        XCTAssertThrowsError(try decode(#"{"mini":{"width":320}}"#))
    }
}
