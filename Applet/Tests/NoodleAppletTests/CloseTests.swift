// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import XCTest

@testable import AppletService
@testable import NoodleApplet

/// Closing a noodlet's window in Applet ends it.
@MainActor final class CloseTests: XCTestCase {
    private func open(_ window: String) async throws -> (runtime: AppletRuntime, package: NoodletPackage, session: NoodletSession) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "CloseTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults), runtime = AppletRuntime(library: library, defaults: defaults)
        let package = try NoodletPackage(url: URL(fileURLWithPath: try botNoodlet([
            "noodlet.json": Data(#"{"version":1,"title":"Radio","runtime":"html","entry":"index.html","window":\#(window)}"#.utf8),
            "index.html": Data("<title>Radio</title>".utf8),
        ], named: "Radio", owner: "bot", root: root)))
        let response = await runtime.openInForeground(package)
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(response.sessionID, response.error ?? "")])
        addTeardownBlock { await MainActor.run { session.stop() } }
        return (runtime, package, session)
    }

    func testClosingEndsANoodletThatSaysNothing() async throws {
        let (_, _, session) = try await open("{}")
        session.web?.window.performClose(nil)
        XCTAssertEqual(session.state, "stopped")
    }

    /// Only an app of its own has the Dock to show that it runs on, and to bring it back.
    func testClosingEndsANoodletThatRunsOnInItsOwnApp() async throws {
        for shape in ["", #","titlebar":"none""#, #","titlebar":"none","cornerRadius":12"#, #","type":"preview""#] {
            let (runtime, package, session) = try await open(#"{"close":"hide"\#(shape)}"#)
            session.web?.window.performClose(nil)
            XCTAssertEqual(session.state, "stopped", shape)
            XCTAssertFalse(runtime.isRunning(package.key), shape)
        }
    }
}
