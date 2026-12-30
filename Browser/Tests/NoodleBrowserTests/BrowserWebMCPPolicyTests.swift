// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import BrowserService
import Foundation
@testable import BrowserEngine
@testable import NoodleBrowser
import XCTest

final class BrowserWebMCPPolicyTests: XCTestCase {
    /// Tools are only what a page registers. Annotated forms are not tools, and nothing watches
    /// the page for them, so busy pages pay nothing for WebMCP.
    @MainActor func testOnlyRegisteredToolsAreListed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = BrowserLibrary(root: root), runtime = BrowserRuntime(library: library)
        defer { runtime.shutdown() }
        let tab = try runtime.makeTab(browserID: try library.create(name: "Work").id)
        _ = tab.web.loadHTMLString("""
            <form toolname="book_table" tooldescription="Book a table"><input name="guest"></form>
            <script>document.modelContext.registerTool({name: 'echo', description: 'Echo', execute: args => args})</script>
            """, baseURL: URL(string: "https://example.com/"))
        try await eventually { (try? await tab.evaluate("return document.readyState")) as? String == "complete" }
        let listed = try await tab.evaluate("return (await __noodleWebMCP.list()).tools.map(t => t.name)") as? [String]
        XCTAssertEqual(listed, ["echo"])
        let watched = try await tab.evaluate("""
            let changes = 0; document.modelContext.ontoolchange = () => changes++;
            document.body.insertAdjacentHTML('beforeend', '<form toolname="order" tooldescription="Order"><input name="dish"></form>');
            await new Promise(resolve => setTimeout(resolve, 50));
            return changes;
            """) as? Int
        XCTAssertEqual(watched, 0, "WebMCP watches the page for changes")
    }
    @MainActor private func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0..<100 where !(await condition()) { try await Task.sleep(for: .milliseconds(50)) }
    }
}
