// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import WebKit
@testable import NoodletRuntime

@MainActor final class InternetAccessTests: XCTestCase {
    func testOnlyOneDecisionPerOpeningAcrossRequestTypes() throws {
        var asked = 0
        XCTAssertNil(NoodletInternetGate(nil))
        XCTAssertNil(NoodletInternetGate(.init(allowed: true)))
        let gate = try XCTUnwrap(NoodletInternetGate(.init(allowed: false) { asked += 1 }))
        gate.attempted(try XCTUnwrap(URL(string: "http://[::1]/")))
        gate.attempted(try XCTUnwrap(URL(string: "data:text/plain,hello")))
        XCTAssertEqual(asked, 0)
        gate.attempted(try XCTUnwrap(URL(string: "wss://remote.invalid/")))
        gate.attempted()
        gate.attempted(try XCTUnwrap(URL(string: "https://remote.invalid/")))
        XCTAssertEqual(asked, 1)
    }

    func testExternalConfirmationOnlyForWebLinksWithoutCredentialsOrWrites() throws {
        var link = URLRequest(url: try XCTUnwrap(URL(string: "https://remote.invalid/path")))
        XCTAssertTrue(NoodletFiles.canConfirmLink(link))
        link.httpMethod = "POST"
        XCTAssertFalse(NoodletFiles.canConfirmLink(link))
        for address in ["https://name@remote.invalid/", "data:text/plain,test", "file:///note"] {
            XCTAssertFalse(NoodletFiles.canConfirmLink(URLRequest(url: try XCTUnwrap(URL(string: address)))))
        }
    }

    func testRestrictedDocumentConfiguration() throws {
        let page = NoodletPage(root: FileManager.default.temporaryDirectory,
                               manifest: NoodletManifest(title: "Shared"), store: MemoryStore(),
                               dataStore: .nonPersistent(), internet: .init(allowed: false), log: { _, _ in })
        defer { page.stop() }
        let configuration = page.web.configuration
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        let scripts = configuration.userContentController.userScripts
        let guardScript = try XCTUnwrap(scripts.first { $0.source.contains("webkitRTCPeerConnection") })
        XCTAssertEqual(guardScript.injectionTime, .atDocumentStart)
        XCTAssertFalse(guardScript.isForMainFrameOnly)
    }

    func testFirstUseAndStopping() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noodlet")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("<script src='helper.js'></script>".utf8).write(to: root.appendingPathComponent("index.html"))
        try Data("window.localLoaded = true".utf8).write(to: root.appendingPathComponent("helper.js"))
        var asked = 0
        let page = NoodletPage(root: root, manifest: NoodletManifest(title: "Shared"), store: MemoryStore(),
                               dataStore: .nonPersistent(), internet: .init(allowed: false) { asked += 1 }, log: { _, _ in })
        defer { page.stop() }
        try await page.load()
        let loaded = try await page.evaluate("return window.localLoaded")
        XCTAssertEqual(loaded, "true")
        XCTAssertEqual(asked, 0)
        let result = try await page.evaluate("""
            await noodle.storage.set('note', 'saved');
            await Promise.all([fetch('https://remote.invalid/one'), fetch('https://remote.invalid/two')].map(p => p.catch(() => null)));
            return await noodle.storage.get('note');
            """)
        XCTAssertEqual(result, #""saved""#)
        XCTAssertEqual(asked, 1)
        page.stop()
        let stopped = await page.handleBridge(operation: "fetch", body: ["id": "three", "url": "https://remote.invalid/"])
        XCTAssertNotNil(stopped.1)
        XCTAssertEqual(asked, 1)
    }
}
