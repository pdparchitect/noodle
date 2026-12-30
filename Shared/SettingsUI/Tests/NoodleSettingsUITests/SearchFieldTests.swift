// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
@testable import NoodleSettingsUI

@MainActor final class SearchFieldTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var text = ""
    }
    private struct Sheet: View {
        @ObservedObject var model: Model
        var body: some View {
            SearchField("Search bots", text: $model.text).frame(width: 300)
        }
    }

    func testTypingClearingAndTextSetElsewhere() throws {
        let model = Model(), window = NSWindow(contentViewController: NSHostingController(rootView: Sheet(model: model)))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func find(_ view: NSView) -> NSSearchField? { view as? NSSearchField ?? view.subviews.lazy.compactMap(find).first }
        window.contentView?.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(window.contentView.flatMap(find))
        XCTAssertEqual(field.placeholderString, "Search bots")
        XCTAssertTrue(window.makeFirstResponder(field))
        func escape() throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        }

        try XCTUnwrap(field.currentEditor()).insertText("ada")
        XCTAssertEqual(model.text, "ada")
        // Escape clears what was typed, and the list it filters with it.
        try escape()
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(model.text, "")

        model.text = "grace"
        let end = Date().addingTimeInterval(15)
        while field.stringValue != "grace", Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(field.stringValue, "grace")

        // The clear button works without the cursor in the field too.
        XCTAssertTrue(window.makeFirstResponder(nil))
        try XCTUnwrap((field.cell as? NSSearchFieldCell)?.cancelButtonCell).performClick(nil)
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(model.text, "")
    }

    func testClearingTextThatWasNeverTyped() throws {
        let model = Model()
        model.text = "ada"
        let window = NSWindow(contentViewController: NSHostingController(rootView: Sheet(model: model)))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func find(_ view: NSView) -> NSSearchField? { view as? NSSearchField ?? view.subviews.lazy.compactMap(find).first }
        window.contentView?.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(window.contentView.flatMap(find))
        try XCTUnwrap((field.cell as? NSSearchFieldCell)?.cancelButtonCell).performClick(nil)
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(model.text, "")
    }
}
