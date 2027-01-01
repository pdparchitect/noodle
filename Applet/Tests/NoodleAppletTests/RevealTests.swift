// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import XCTest

@testable import NoodleApplet
@testable import NoodletRuntime

/// A noodlet shows its own saved files in Finder, only on a click, and never opens one.
@MainActor final class RevealTests: XCTestCase {
    private var shown: [URL] = []

    override func setUp() async throws {
        let select = NoodletFiles.select
        NoodletFiles.select = { [unowned self] in shown.append($0) }
        addTeardownBlock { await MainActor.run { NoodletFiles.select = select } }
    }

    private func makeRunner(viewer: Bool = false) throws -> (WebRunner, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let data = root.appendingPathComponent("Data")
        try FileManager.default.createDirectory(at: data.appendingPathComponent("A"), withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: data.appendingPathComponent("A/note.txt"))
        let package = try NoodletPackage.install(htmlNoodlet("Disk"), to: root.appendingPathComponent("Disk.noodlet"))
        let runner = WebRunner(
            package: package, dataRoot: data, log: AppletLog(url: root.appendingPathComponent("log.txt")),
            size: CGSize(width: 300, height: 200), storeID: UUID(), rememberFrame: false, isViewer: viewer)
        addTeardownBlock {
            await MainActor.run { runner.stop() }
            try? FileManager.default.removeItem(at: root)
        }
        return (runner, data)
    }

    private func click(_ runner: WebRunner, secondsAgo: Double = 0) throws {
        NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 100, y: 100), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime - secondsAgo, windowNumber: runner.window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }

    private func reveal(_ path: String, in runner: WebRunner) async -> (Any?, String?) {
        await runner.handleBridge(operation: "reveal", body: ["operation": "reveal", "path": path])
    }

    func testViewerHasNoFinderAccessEvenWithAClick() async throws {
        let (runner, _) = try makeRunner(viewer: true)
        XCTAssertFalse(runner.page.features.contains("reveal"))
        try click(runner)
        let result = await reveal("A", in: runner)
        XCTAssertNotNil(result.1)
        XCTAssertTrue(shown.isEmpty)
    }

    func testEachClickShowsOneItem() async throws {
        let (runner, data) = try makeRunner()
        runner.window.orderBack(nil)
        XCTAssertTrue(runner.page.features.contains("reveal"))
        let unasked = await reveal("A", in: runner)
        XCTAssertNotNil(unasked.1, "Finder opened without a click")
        try click(runner)
        let folder = await reveal("A", in: runner)
        XCTAssertEqual(folder.0 as? Bool, true, folder.1 ?? "")
        let again = await reveal("A/note.txt", in: runner)
        XCTAssertNotNil(again.1, "one click opened Finder twice")
        try click(runner, secondsAgo: 30)
        let late = await reveal("A", in: runner)
        XCTAssertNotNil(late.1, "an old click opened Finder")
        XCTAssertEqual(shown.map(\.path), [data.appendingPathComponent("A").path])
    }

    func testNothingOutsideTheNoodletsDataIsShown() async throws {
        let (runner, data) = try makeRunner()
        runner.window.orderBack(nil)
        try FileManager.default.createSymbolicLink(at: data.appendingPathComponent("out"), withDestinationURL: URL(fileURLWithPath: "/Applications"))
        for path in ["../Disk.noodlet", "/Applications", "out", "out/Safari.app", ""] {
            try click(runner)
            let answer = await reveal(path, in: runner)
            XCTAssertNotNil(answer.1, path)
        }
        try click(runner)
        let missing = await reveal("nothing.txt", in: runner)
        XCTAssertEqual(missing.0 as? Bool, false)
        XCTAssertTrue(shown.isEmpty)
    }

    func testANoodletOutOfSightShowsNothing() async throws {
        let (runner, _) = try makeRunner()
        runner.window.orderBack(nil)
        try click(runner)
        runner.window.orderOut(nil)
        let answer = await reveal("A", in: runner)
        XCTAssertNotNil(answer.1)
        XCTAssertTrue(shown.isEmpty)
    }
}
