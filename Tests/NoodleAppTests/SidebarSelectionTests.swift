// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class SidebarSelectionTests: XCTestCase {
    /// A click in the sidebar moves focus on to the message field; the selected row must stay in the accent there,
    /// as it is while the list is focused, rather than greying.
    func testSelectedRowStaysEmphasizedWhenFocusMovesToTheMessageField() async throws {
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                               styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SidebarFixture())
        window.contentView?.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        defer { window.close(); window.contentView = nil }

        func first<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
            if let match = view as? T { return match }
            return view?.subviews.lazy.compactMap { first(type, in: $0) }.first
        }
        func selectedRow() -> NSTableRowView? {
            guard let table = first(NSTableView.self, in: window.contentView), table.selectedRow >= 0 else { return nil }
            return table.rowView(atRow: table.selectedRow, makeIfNecessary: false)
        }
        for _ in 0..<200 where selectedRow() == nil { try await Task.sleep(for: .milliseconds(10)) }
        let table = try XCTUnwrap(first(NSTableView.self, in: window.contentView))
        let field = try XCTUnwrap(first(NSTextField.self, in: window.contentView))

        // Clicked: the list is focused. A test process is never the active app, so the list does not draw its own
        // accent here even then; what matters is the row once focus has moved on.
        XCTAssertTrue(window.makeFirstResponder(table))
        // Then the message field takes focus, as it does after a click in the sidebar.
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(window.firstResponder === table)
        for _ in 0..<200 where selectedRow()?.isEmphasized != true { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(selectedRow()?.isEmphasized, true, "The selected row must keep the accent when focus moves on")
    }
}

/// The test process is not the active app, so its windows are never key on their own.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

private struct SidebarFixture: View {
    @State private var selection: String? = "Ada"
    @State private var message = ""

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(["Ada", "Grace", "Linus"], id: \.self) { Text($0).tag($0) }
            }
            .listStyle(.sidebar)
            .modifier(ConversationListKeyboardNavigation(hasSelection: selection != nil, selection: selection,
                                                         searchIsFocused: false, focusComposer: {}))
            .frame(width: 220)
            TextField("Message", text: $message)
        }
    }
}
