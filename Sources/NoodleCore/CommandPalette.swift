// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What the command palette lists. Bots and groups come first, as the switcher it mostly is, then noodlets,
/// computers and browsers, then commands, which act on what the window shows.
public enum CommandPaletteKind: Sendable {
    case bot, group, noodlet, machine, browser, command

    /// Which typed prefix narrows the palette to this kind.
    public var scope: CommandPaletteScope {
        switch self {
        case .bot: .bots
        case .group: .groups
        case .noodlet, .machine, .browser: .library
        case .command: .commands
        }
    }

    fileprivate var section: Int {
        switch self {
        case .bot, .group: 0
        case .noodlet, .machine, .browser: 1
        case .command: 2
        }
    }
}

/// A first character that narrows the palette to one kind, as `>` narrows Visual Studio Code's to commands.
public enum CommandPaletteScope: Character, CaseIterable, Sendable {
    case commands = ">"
    case bots = "@"
    /// Groups, and the Investigations and Missions that are groups too.
    case groups = "#"
    /// Noodlets, computers and browsers.
    case library = "!"
}

/// What was typed: an optional scope, then the term.
public struct CommandPaletteQuery: Equatable, Sendable {
    public let scope: CommandPaletteScope?
    public let term: String

    public init(scope: CommandPaletteScope?, term: String) {
        self.scope = scope
        self.term = term
    }

    public init(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.first, let scope = CommandPaletteScope(rawValue: first) {
            self.init(scope: scope, term: text.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            self.init(scope: nil, term: text)
        }
    }
}

/// One thing the palette can find. Keywords find it too, below a title that matches: a bot's description, a
/// group's bots, the name of what a command acts on.
public struct CommandPaletteEntry<ID: Hashable>: Identifiable {
    public var id: ID
    public var kind: CommandPaletteKind
    public var title: String
    public var keywords: [String]
    /// Whether a message can be sent there now: only ever a bot or group.
    public var takesMessages: Bool

    public init(id: ID, kind: CommandPaletteKind, title: String, keywords: [String] = [], takesMessages: Bool = true) {
        self.id = id
        self.kind = kind
        self.title = title
        self.keywords = keywords
        self.takesMessages = takesMessages
    }
}

public enum CommandPalette {
    public struct Completion: Equatable, Sendable {
        /// Only this part is drawn after the caret. Accepting uses the name's own case and accents.
        public let suffix: String
        public let replacement: String
    }

    /// A partial name at the start of the selected conversation, never a keyword or a message.
    public static func completion<ID>(in text: String, for entry: CommandPaletteEntry<ID>) -> Completion? {
        let query = CommandPaletteQuery(text)
        guard entry.kind == .bot || entry.kind == .group, !query.term.isEmpty,
              query.scope == nil || query.scope == entry.kind.scope else { return nil }
        // Spaces inside a name, including the one just typed, count towards the offer.
        let term = query.term + text.reversed().prefix(while: \.isWhitespace).reversed()
        let name = entry.title
        guard let match = name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .anchored], locale: .current),
              match.upperBound < name.endIndex else { return nil }
        let replacement = query.scope.map { String($0.rawValue) + name + " " } ?? name
        return Completion(suffix: String(name[match.upperBound...]), replacement: replacement)
    }

    /// The entries `text` finds, best first. With nothing typed, everything but commands, as given; a prefix alone
    /// lists all of its kind. Otherwise a title that starts with the term beats one with a word that does, which
    /// beats one with the term anywhere, which beats a keyword. Case and accents never matter, as in the sidebar's
    /// search. Ties keep conversations first, then the order given, which callers make the most recent first.
    /// A message, as `message` reads it, finds who it is for.
    public static func results<ID>(_ entries: [CommandPaletteEntry<ID>], for text: String) -> [CommandPaletteEntry<ID>] {
        if let message = message(in: text, to: entries) { return message.recipients }
        let query = CommandPaletteQuery(text)
        let scoped = entries.enumerated().filter { item in query.scope.map { item.element.kind.scope == $0 } ?? true }
        let ranked: [(rank: Int, index: Int, entry: CommandPaletteEntry<ID>)] = scoped.compactMap { index, entry in
            if query.term.isEmpty {
                return query.scope == nil && entry.kind == .command ? nil : (0, index, entry)
            }
            return rank(of: entry, for: query.term).map { ($0, index, entry) }
        }
        return ranked.sorted {
            ($0.rank, $0.entry.kind.section, $0.index) < ($1.rank, $1.entry.kind.section, $1.index)
        }.map(\.entry)
    }

    /// The message in `@James have a look`, or with # one to a group, and who it is for: the whole name, whatever its
    /// case, then the words. Where one name starts another, the longer counts, also while it is still being typed. More
    /// than one of the same name are all given, to choose from.
    public static func message<ID>(in text: String, to entries: [CommandPaletteEntry<ID>])
        -> (recipients: [CommandPaletteEntry<ID>], body: String)? {
        let query = CommandPaletteQuery(text)
        guard let scope = query.scope, scope == .bots || scope == .groups, !query.term.isEmpty else { return nil }
        let scoped = entries.filter { $0.kind.scope == scope }
        // A title found by all that was typed is still being searched for.
        guard !scoped.contains(where: { rank(of: $0, for: query.term).map { $0 < 3 } ?? false }) else { return nil }
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",:"))
        var recipients: [CommandPaletteEntry<ID>] = [], body = ""
        for entry in scoped {
            let name = entry.title.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, let found = query.term.range(of: name, options: [.caseInsensitive, .diacriticInsensitive, .anchored],
                                                              locale: .current) else { continue }
            let rest = query.term[found.upperBound...]
            guard let next = rest.unicodeScalars.first, separators.contains(next) else { continue }
            let words = rest.trimmingCharacters(in: separators)
            guard !words.isEmpty else { continue }
            // The longer the name, the less is left.
            if recipients.isEmpty || words.count < body.count {
                recipients = [entry]; body = words
            } else if words.count == body.count {
                recipients.append(entry)
            }
        }
        // A name that takes no messages now still keeps this one from going to a shorter name it starts with.
        let able = recipients.filter(\.takesMessages)
        return able.isEmpty ? nil : (able, body)
    }

    private static func rank<ID>(of entry: CommandPaletteEntry<ID>, for term: String) -> Int? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let title = entry.title
        var start = title.startIndex, best: Int?
        while start < title.endIndex, let found = title.range(of: term, options: options, range: start..<title.endIndex, locale: .current) {
            if found.lowerBound == title.startIndex { return 0 }
            let before = title[title.index(before: found.lowerBound)]
            best = min(best ?? 2, before.isLetter || before.isNumber ? 2 : 1)
            start = title.index(after: found.lowerBound)
        }
        if let best { return best }
        return entry.keywords.contains { $0.range(of: term, options: options, locale: .current) != nil } ? 3 : nil
    }
}
