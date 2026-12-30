// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodletRuntime
import SwiftUI
import XCTest
import NoodleRuntimeSettings
@testable import Noodle

@MainActor final class PreviewHeaderTests: XCTestCase {
    /// A link or switch in a preview's header takes its own clicks, whether AppKit or SwiftUI draws it; the rest of
    /// the header drags the window.
    func testWhatSitsInAHeaderTakesItsOwnClicks() throws {
        let link = NSHostingView(rootView: Button("Run on Hub") {}.buttonStyle(.plain).font(.system(size: 11, weight: .medium)))
        let frame = AnnotationPreviewFrame(content: NSView(), filename: "Orbit", kindLabel: "Noodlet", accessory: link)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .fullSizeContentView],
                             backing: .buffered, defer: false)
        window.contentView = frame
        defer { window.close() }
        frame.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(link.frame.width, 0)

        let center = link.convert(NSPoint(x: link.bounds.midX, y: link.bounds.midY), to: frame.superview)
        let hit = try XCTUnwrap(frame.hitTest(center))
        XCTAssertTrue(hit === link || hit.isDescendant(of: link), "\(hit)")

        let title = try XCTUnwrap(frame.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Orbit" })
        let titleHit = frame.hitTest(title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: frame.superview))
        XCTAssertFalse(titleHit === title, "The title drags the window")
    }

    private func readied(_ manifest: String, places: NoodletPlaces, hubRuns: Bool = true) async throws -> HubNoodletRun {
        let run = HubNoodletRun(target: HubSurfaceTarget(conversationID: UUID(), attachmentID: UUID(), title: "Orbit", noodlet: true), places: places)
        let noodlet = LinkNoodlet(grant: UUID(), noodletID: UUID(), revision: "1", byteCount: 1, manifest: Data(manifest.utf8))
        try await run.use(try await LinkNoodletSession.open(.card(conversationID: UUID(), attachmentID: UUID())) { _ in .noodlet(noodlet) }, hubRuns: hubRuns)
        return run
    }

    /// A Hub noodlet's header says where it runs and offers the other place, once it is known to run in both.
    func testANoodletsHeaderShowsWhereItRunsAndSwitches() async throws {
        let suite = "preview-header-\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let places = NoodletPlaces(defaults: defaults)

        let waiting = HubNoodletRun(target: HubSurfaceTarget(conversationID: UUID(), attachmentID: UUID(), title: "Orbit", noodlet: true), places: places)
        XCTAssertTrue(HubNoodletSwitch(run: waiting).isHidden, "Nothing to choose before it is ready")

        let run = try await readied(#"{"version":1,"title":"Orbit","runtime":"html","entry":"index.html","runs":"hub"}"#, places: places)
        let control = HubNoodletSwitch(run: run)
        XCTAssertFalse(control.isHidden)
        XCTAssertEqual((0..<control.segmentCount).map { control.label(forSegment: $0) }, ["This Mac", "Hub"])
        XCTAssertEqual(control.selectedSegment, 1)
        control.choose(0)
        XCTAssertEqual(run.place, .device)
        // Changed from its card's menu, the header follows.
        run.choose(.hub)
        run.choose(.device)
        for _ in 0..<100 where control.selectedSegment != 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(control.selectedSegment, 0)

        let camera = try await readied(#"{"version":1,"title":"Mirror","runtime":"html","entry":"index.html","permissions":["camera"]}"#, places: places)
        XCTAssertTrue(HubNoodletSwitch(run: camera).isHidden, "Only this Mac can run it")

        let refused = try await readied(#"{"version":1,"title":"Orbit","runtime":"html","entry":"index.html","runs":"hub"}"#, places: places, hubRuns: false)
        XCTAssertEqual(refused.place, .device, "Its Hub does not run noodlets for this person")
        XCTAssertTrue(HubNoodletSwitch(run: refused).isHidden)
        refused.choose(.hub)
        XCTAssertEqual(refused.place, .device)
    }
}
