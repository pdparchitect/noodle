// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Testing
@testable import TerminalCore

struct EmojiComposerTests {
    @Test func narrowWidenMoveChooseAndUndo() {
        var menu = EmojiComposer(), draft = [DraftItem](), cursor = 0
        menu.type(":sm", in: &draft, cursor: &cursor)
        let count = menu.count
        #expect(menu.label(at: 0) == "😄  smile")
        #expect(menu.label(at: 1) == "😏  smirk")
        menu.type("il", in: &draft, cursor: &cursor)
        #expect(menu.count < count)
        draft.removeLast(2)
        cursor -= 2
        menu.refresh(&draft, cursor: &cursor)
        #expect(menu.count == count)
        menu.move(-1)
        #expect(menu.selection == 0)
        menu.move(1)
        menu.choose(in: &draft, cursor: &cursor)
        #expect(!menu.isOpen && cursor == 1)
        #expect(draft.first?.character == "😏")
        menu.undoChoice(in: &draft, cursor: &cursor)
        #expect(String(draft.compactMap(\.character)) == ":sm")
        #expect(cursor == 3 && !menu.isOpen)
        menu.type(" :sm", in: &draft, cursor: &cursor)
        #expect(menu.label(at: 0) == "😏  smirk")
        menu.reset()
        #expect(!menu.isOpen && String(draft.compactMap(\.character)) == ":sm :sm")
    }

    @Test func completeNamesWithinOneReadAndUndoLast() {
        var menu = EmojiComposer(), draft = [DraftItem](), cursor = 0
        menu.type("🧑🏽‍💻 :smile: :heart:", in: &draft, cursor: &cursor)
        #expect(String(draft.compactMap(\.character)) == "🧑🏽‍💻 😄 ❤️")
        #expect(cursor == 5 && !menu.isOpen)
        menu.undoChoice(in: &draft, cursor: &cursor)
        #expect(String(draft.compactMap(\.character)) == "🧑🏽‍💻 😄 :heart:")
        #expect(!menu.isOpen && cursor == draft.count)
    }

    @Test func clickInMiddleRestoresSuffixAndInsertionPoint() {
        var menu = EmojiComposer()
        var draft = "🧑🏽‍💻 (:sle:) ok".map(DraftItem.letter)
        var cursor = 5
        menu.type("mi", in: &draft, cursor: &cursor)
        menu.choose(0, in: &draft, cursor: &cursor)
        #expect(String(draft.compactMap(\.character)) == "🧑🏽‍💻 (😄) ok")
        #expect(cursor == 4)
        menu.undoChoice(in: &draft, cursor: &cursor)
        #expect(String(draft.compactMap(\.character)) == "🧑🏽‍💻 (:smile:) ok")
        #expect(cursor == 7)
    }

    @Test func pasteLeavesNamesIntactAndCancelsSuggestions() {
        var menu = EmojiComposer(), draft = [DraftItem](), cursor = 0
        menu.type(":sm", in: &draft, cursor: &cursor)
        #expect(menu.isOpen)
        menu.insertLiteral("ile: :sm", in: &draft, cursor: &cursor)
        #expect(!menu.isOpen)
        #expect(String(draft.compactMap(\.character)) == ":smile: :sm")
        #expect(cursor == draft.count)
    }

    @Test func literalInput() {
        for text in [":", ":D", ":)", "note:this", "10:30", "https://", ":happy:", ":nonexistent",
                     "/send :smile:", "inline ` :smile:", "```swift\n:smile:", "~~~\n:sm", "    :sm"] {
            var menu = EmojiComposer(), draft = [DraftItem](), cursor = 0
            menu.type(text, in: &draft, cursor: &cursor)
            #expect(!menu.isOpen)
            #expect(String(draft.compactMap(\.character)) == text)
        }
    }
}
