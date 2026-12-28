// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleWindowsApp

@MainActor struct ComputerTerminalTests {
    @Test func outputIsEmulatedAcrossChunksAndKeepsUnicode() {
        let screen = TerminalScreen()
        screen.resize(columns: 30, rows: 4)
        let bytes = Data("first\r\n\u{1b}[32mCafé 世界\u{1b}[0m\r\nabc\rQ".utf8)
        for byte in bytes { screen.feed(Data([byte])) }
        #expect(screen.text(in: 0...89) == "first\r\nCafé 世界\r\nQbc")
        #expect(screen.text(in: 30...33) == "Café")
    }

    @Test func typingUsesTheApplicationsArrowAndPasteModes() {
        let screen = TerminalScreen()
        let up = Shortcuts.Key(code: 38, control: false, shift: false, alt: false)
        #expect(screen.keys(up) == Data("\u{1b}[A".utf8))
        #expect(!screen.bracketedPaste)
        screen.feed(Data("\u{1b}[?1h\u{1b}[?2004h".utf8))
        #expect(screen.keys(up) == Data("\u{1b}OA".utf8))
        #expect(screen.bracketedPaste)
        #expect(screen.keys(.init(code: 67, control: true, shift: false, alt: false)) == Data([3]))
        #expect(screen.keys(.init(code: 67, control: false, shift: false, alt: false)) == nil)
        #expect(screen.keys(.init(code: 9, control: false, shift: true, alt: false)) == Data("\u{1b}[Z".utf8))
    }

    @Test func selectionJoinsSoftWrapsAndScrollbackFollowsAgain() {
        let screen = TerminalScreen()
        screen.resize(columns: 10, rows: 3)
        screen.feed(Data("1234567890ab\r\nthird".utf8))
        #expect(screen.text(in: 0...29) == "1234567890ab\r\nthird")
        screen.feed(Data("\r\nfourth\r\nfifth".utf8))
        screen.scroll(by: 10)
        #expect(screen.text(in: 0...9) == "1234567890")
        screen.follow()
        #expect(screen.text(in: 20...29) == "fifth")
    }

    @Test func hiddenTextAndClipboardQueriesNeverBecomeCopiedContent() {
        let screen = TerminalScreen()
        var replies = Data()
        screen.reply = { replies.append($0) }
        screen.feed(Data("a\u{1b}[8mb\u{1b}[0mc\u{1b}]52;c;?\u{7}".utf8))
        #expect(screen.text(in: 0...2) == "a c")
        #expect(replies.isEmpty)
    }
}
