// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class CommandPaletteSheetTests: XCTestCase {
    private var window: NSPanel!

    private func open(_ items: [CommandPaletteItem], choose: @escaping (CommandPaletteItem) -> Void) throws {
        window = NSPanel(contentRect: NSRect(x: -3000, y: -3000, width: 560, height: 420), styleMask: [.titled, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in self.window.close() }
        let host = NSHostingView(rootView: CommandPaletteSheet(items: items, choose: choose))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        func field(in view: NSView) -> NSTextField? { (view as? NSTextField) ?? view.subviews.lazy.compactMap(field).first }
        if !(window.firstResponder is NSTextView) { window.makeFirstResponder(try XCTUnwrap(field(in: host))) }
    }

    private func press(_ code: UInt16, _ characters: String, times: Int = 1) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            for count in 0..<(type == .keyDown ? times : 1) {
                window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: count > 0, keyCode: code)))
            }
        }
    }

    /// SwiftUI gives every repeat of a held key to the handler of its first press.
    func testHoldingAnArrowKeyMovesThroughTheList() throws {
        var chosen: String?
        try open((0..<20).map { CommandPaletteItem(id: "\($0)", kind: .bot, title: "Bot \($0)", icon: AnyView(EmptyView())) {} }) { chosen = $0.id }
        try press(125, "\u{F701}", times: 10)
        try press(126, "\u{F700}", times: 3)
        try press(36, "\r")
        XCTAssertEqual(chosen, "7")
    }

    /// A name and more words open the conversation, then send them there; the name alone only opens it.
    func testANameAndTextOpensTheConversationAndSendsIt() throws {
        for (typed, expected) in [("@james", ["open"]), ("@james Have a look", ["open", "Have a look"])] {
            var done: [String] = []
            let james = CommandPaletteItem(id: "james", kind: .bot, title: "James", icon: AnyView(EmptyView()),
                                           send: { done.append($0) }) { done.append("open") }
            try open([james]) { $0.run() }
            try XCTUnwrap(window.firstResponder as? NSTextView).insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
            try press(36, "\r")
            XCTAssertEqual(done, expected, typed)
        }
    }

    /// One that takes no messages now, such as a closed Investigation, is not offered the text.
    func testTextForOneThatTakesNoMessagesFindsNothing() throws {
        var chosen = 0
        try open([CommandPaletteItem(id: "james", kind: .bot, title: "James", icon: AnyView(EmptyView())) {}]) { _ in chosen += 1 }
        try XCTUnwrap(window.firstResponder as? NSTextView).insertText("@james Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        try press(36, "\r")
        XCTAssertEqual(chosen, 0)
    }
}
