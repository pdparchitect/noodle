// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import XCTest

@testable import AppletService
@testable import NoodleApplet

/// What closing a noodlet's window does: ends it, or with "close": "hide" puts the window away
/// while the noodlet runs on.
@MainActor final class CloseTests: XCTestCase {
    private func open(_ window: String) async throws -> (runtime: AppletRuntime, package: NoodletPackage, session: NoodletSession) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "CloseTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults), runtime = AppletRuntime(library: library, defaults: defaults)
        let package = try NoodletPackage(url: URL(fileURLWithPath: try botNoodlet([
            "noodlet.json": Data(#"{"version":1,"title":"Radio","runtime":"html","entry":"index.html","window":\#(window)}"#.utf8),
            "index.html": Data("<title>Radio</title><script>window.seen=[];addEventListener('hiddenchange',e=>seen.push(e.detail.hidden))</script>".utf8),
        ], named: "Radio", owner: "bot", root: root)))
        let response = await runtime.openInForeground(package)
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(response.sessionID, response.error ?? "")])
        addTeardownBlock { await MainActor.run { session.stop() } }
        return (runtime, package, session)
    }

    /// The page hears of it in its own time.
    private func seen(_ session: NoodletSession, _ expected: String) async throws {
        var seen = ""
        for _ in 0..<100 where seen != expected {
            seen = try await session.web?.evaluate("return seen.join()").trimmingCharacters(in: ["\""]) ?? ""
            if seen != expected { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertEqual(seen, expected)
    }

    func testClosingEndsANoodletThatSaysNothing() async throws {
        let (_, _, session) = try await open("{}")
        session.web?.window.performClose(nil)
        XCTAssertEqual(session.state, "stopped")
    }

    func testAHiddenNoodletRunsOnHeardUntilItIsOpenedAgain() async throws {
        for shape in ["", #","titlebar":"none""#, #","titlebar":"none","cornerRadius":12"#, #","type":"preview""#] {
            let (runtime, package, session) = try await open(#"{"close":"hide"\#(shape)}"#)
            let web = try XCTUnwrap(session.web)
            web.window.performClose(nil)
            XCTAssertEqual(session.state, "running", shape)
            XCTAssertFalse(web.window.isVisible, shape)
            XCTAssertFalse(web.muted, "closing a player's window silenced it\(shape)")
            XCTAssertTrue(runtime.isRunning(package.key), shape)
            try await seen(session, "true")

            let again = await runtime.openInForeground(package)
            XCTAssertEqual(again.sessionID, session.id, "opened a second one\(shape)")
            XCTAssertTrue(web.window.isVisible, shape)
            try await seen(session, "true,false")

            web.window.performClose(nil)
            runtime.stop(package.key)
            XCTAssertEqual(session.state, "stopped", shape)
        }
    }

    /// Opened again, it is the full window the person sees, not the small one they closed.
    func testAMiniWindowComesBackFullSize() async throws {
        let (runtime, package, session) = try await open(#"{"close":"hide","width":700,"mini":{"width":320,"height":240}}"#)
        let web = try XCTUnwrap(session.web)
        XCTAssertTrue(web.mini.shrink())
        web.window.performClose(nil)
        XCTAssertEqual(session.state, "running")
        _ = await runtime.openInForeground(package)
        XCTAssertFalse(web.mini.isMini)
        XCTAssertEqual(web.window.contentRect(forFrameRect: web.window.frame).width, 700)
    }
}
