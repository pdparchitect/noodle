// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A shortcode being edited, in the UTF-16 coordinates used by the Mac and Windows text fields.
public struct EmojiCompletion: Equatable, Sendable {
    public struct Match: Equatable, Sendable {
        public let emoji: String
        public let name: String
    }

    public let range: NSRange
    public let query: String
    public let matches: [Match]
    /// A closing colon completes an exact name, never a search tag.
    public let isComplete: Bool

    private struct Entry: Sendable {
        let emoji: String
        let names: [String]
        let tags: [String]
    }

    private static let entries: [Entry] = {
        var rows = emojiNames.split(separator: "\n").map { row in
            let fields = row.split(separator: " ")
            return Entry(emoji: String(fields[0]), names: fields[1].split(separator: ",").map(String.init),
                         tags: fields.dropFirst(2).map(String.init))
        }
        // Prefer common reactions to variations (smile before smiley and smile_cat).
        let favourites = ["smile", "smirk", "heart", "thumbsup", "wave", "tada", "joy", "fire", "rocket"]
        for name in favourites.reversed() {
            if let index = rows.firstIndex(where: { $0.names.contains(name) }) {
                let entry = rows.remove(at: index)
                rows.insert(entry, at: 0)
            }
        }
        return rows
    }()

    public static func request(in text: String, selection: NSRange, recent: [String] = []) -> Self? {
        guard selection.length == 0, let caret = Range(selection, in: text)?.lowerBound,
              caret > text.startIndex else { return nil }
        let closed = text[text.index(before: caret)] == ":"
        let end = closed ? text.index(before: caret) : caret
        var start = end
        var length = 0
        while start > text.startIndex {
            let previous = text.index(before: start)
            guard isNameCharacter(text[previous]) else { break }
            start = previous
            length += 1
            if length > 64 { return nil }
        }
        guard start > text.startIndex, start < end else { return nil }
        let colon = text.index(before: start)
        guard text[colon] == ":" else { return nil }
        if let previous = text[..<colon].last, !previous.isWhitespace && !"([{".contains(previous) { return nil }
        guard !insideCode(text[..<colon]) else { return nil }
        let typed = text[start..<end]
        // :D, :p and :o are smileys people type themselves. One more letter opens the list.
        let smiley = ["D", "P", "p", "O", "o", "X", "x"].contains(String(typed))
        guard closed || (!smiley && typed.first?.isLetter == true) else { return nil }
        let query = typed.lowercased()
        let matches = search(query, exact: closed, recent: recent)
        guard !matches.isEmpty else { return nil }
        // When editing in the middle, replace the rest of that name and its optional closing colon too.
        var limit = caret
        if !closed {
            while limit < text.endIndex, isNameCharacter(text[limit]) { limit = text.index(after: limit) }
            if limit < text.endIndex, text[limit] == ":" { limit = text.index(after: limit) }
        }
        return Self(range: NSRange(colon..<limit, in: text), query: query, matches: matches, isComplete: closed)
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "_+-".contains(character))
    }

    /// Exact names, then prefixes, then words and tags. Within each group most recently used emoji come first.
    private static func search(_ query: String, exact: Bool, recent: [String]) -> [Match] {
        let component = "_" + query
        var prefixes: [Match] = [], words: [Match] = []
        var full: Match?
        for entry in entries {
            if entry.names.contains(query) {
                let match = Match(emoji: entry.emoji, name: query)
                if exact { return [match] }
                full = match
            } else if !exact {
                if let name = entry.names.first(where: { $0.hasPrefix(query) }) {
                    prefixes.append(Match(emoji: entry.emoji, name: name))
                } else if entry.tags.contains(where: { $0.hasPrefix(query) }) ||
                            entry.names.contains(where: { $0.contains(component) }) {
                    words.append(Match(emoji: entry.emoji, name: entry.names[0]))
                }
            }
        }
        var rank: [String: Int] = [:]
        for (index, emoji) in recent.enumerated() where rank[emoji] == nil { rank[emoji] = index }
        func ranked(_ matches: [Match]) -> [Match] {
            guard !rank.isEmpty else { return matches }
            return matches.sorted { (rank[$0.emoji] ?? recent.count) < (rank[$1.emoji] ?? recent.count) }
        }
        return [full].compactMap { $0 } + ranked(prefixes) + ranked(words)
    }

    /// Parse the unfinished prefix, including open backticks that have no matching closer yet.
    private static func insideCode(_ prefix: Substring) -> Bool {
        var fence: Substring?
        for line in prefix.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if let marker = fence {
                if trimmed.hasPrefix(marker), trimmed.drop(while: { $0 == marker.first! }).allSatisfy(\.isWhitespace) {
                    fence = nil
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = trimmed.prefix(while: { $0 == trimmed.first! })
                continue
            }
            guard line.endIndex == prefix.endIndex else { continue }
            if line.hasPrefix("    ") || line.hasPrefix("\t") { return true }
            var ticks = 0
            var rest = line
            while let tick = rest.firstIndex(of: "`") {
                let count = rest[tick...].prefix(while: { $0 == "`" }).count
                if ticks == count { ticks = 0 } else if ticks == 0 { ticks = count }
                rest = rest[tick...].dropFirst(count)
            }
            return ticks > 0
        }
        return fence != nil
    }
}
