// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleEmoji

/// A draft uses one slot per letter or attachment. Shared search uses UTF-16 offsets.
package struct EmojiComposer {
    private var request: EmojiCompletion?
    private var replacement = 0..<0
    private var recent: [String] = []
    private var undo: (index: Int, original: [DraftItem], cursor: Int)?
    package private(set) var selection = 0
    package var isOpen: Bool { request != nil }
    package var count: Int { request?.matches.count ?? 0 }

    package init() {}

    package func label(at index: Int) -> String {
        guard let match = request?.matches[index] else { return "" }
        return "\(match.emoji)  \(match.name)"
    }

    package mutating func reset() {
        request = nil
        selection = 0
        undo = nil
    }

    /// Bracketed paste, prompts and slash commands insert text without opening or accepting a suggestion.
    package mutating func insertLiteral(_ text: String, in input: inout [DraftItem], cursor: inout Int) {
        reset()
        let items = text.replacingOccurrences(of: "\t", with: "    ").map(DraftItem.letter)
        input.insert(contentsOf: items, at: cursor)
        cursor += items.count
    }

    /// A read can contain several keystrokes. Expand a closing colon before inserting the next word.
    package mutating func type(_ text: String, in input: inout [DraftItem], cursor: inout Int) {
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(of: ":").map { text.index(after: $0) } ?? text.endIndex
            let items = text[start..<end].map(DraftItem.letter)
            input.insert(contentsOf: items, at: cursor)
            cursor += items.count
            refresh(&input, cursor: &cursor, expand: true)
            start = end
        }
    }

    package mutating func refresh(_ input: inout [DraftItem], cursor: inout Int, expand: Bool = false) {
        reset()
        guard cursor > 0, input.first?.character != "/" else { return }
        // Avoid searching ordinary prose. A shortcode contains at most 64 ASCII name characters.
        guard input[..<cursor].suffix(66).contains(where: { $0.character == ":" }) else { return }
        let letters = input.map { $0.character ?? "\u{FFFC}" }
        let caret = NSRange(location: String(letters[..<cursor]).utf16.count, length: 0)
        guard let found = EmojiCompletion.request(in: String(letters), selection: caret, recent: recent),
              expand || !found.isComplete else { return }
        // Only the shortcode itself is ASCII. Work relative to the caret so preceding multi-scalar
        // emoji, separately entered combining marks and attachment chips keep their original slots.
        let start = cursor - (caret.location - found.range.location)
        replacement = start..<(start + found.range.length)
        request = found
        if found.isComplete { choose(in: &input, cursor: &cursor) }
    }

    package mutating func move(_ step: Int) {
        selection = max(0, min(count - 1, selection + step))
    }

    package mutating func choose(_ index: Int? = nil, in input: inout [DraftItem], cursor: inout Int) {
        let index = index ?? selection
        guard let request, request.matches.indices.contains(index) else { return }
        let emoji = request.matches[index].emoji
        guard emoji.count == 1, let character = emoji.first else { return }
        undo = (replacement.lowerBound, Array(input[replacement]), cursor)
        input.replaceSubrange(replacement, with: [DraftItem.letter(character)])
        cursor = replacement.lowerBound + 1
        recent.removeAll { $0 == emoji }
        recent.insert(emoji, at: 0)
        if recent.count > 32 { recent.removeLast() }
        self.request = nil
    }

    package mutating func undoChoice(in input: inout [DraftItem], cursor: inout Int) {
        guard let undo else { return }
        input.replaceSubrange(undo.index...undo.index, with: undo.original)
        cursor = undo.cursor
        reset()
    }
}
