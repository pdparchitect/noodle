// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class CommandPaletteSheetTests: XCTestCase {
    /// SwiftUI gives every repeat of a held key to the handler of its first press.
    func testHoldingAnArrowKeyMovesThroughTheList() throws {
        var chosen: String?
        let items = (0..<20).map { CommandPaletteItem(id: "\($0)", kind: .bot, title: "Bot \($0)", icon: AnyView(EmptyView())) {} }
        let window = NSPanel(contentRect: NSRect(x: -3000, y: -3000, width: 560, height: 420), styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: CommandPaletteSheet(items: items) { chosen = $0.id })
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        func field(in view: NSView) -> NSTextField? { (view as? NSTextField) ?? view.subviews.lazy.compactMap(field).first }
        if !(window.firstResponder is NSTextView) { window.makeFirstResponder(try XCTUnwrap(field(in: host))) }
        func press(_ code: UInt16, _ characters: String, times: Int = 1) throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                for count in 0..<(type == .keyDown ? times : 1) {
                    window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: count > 0, keyCode: code)))
                }
            }
        }
        try press(125, "\u{F701}", times: 10)
        try press(126, "\u{F700}", times: 3)
        try press(36, "\r")
        XCTAssertEqual(chosen, "7")
    }
}
