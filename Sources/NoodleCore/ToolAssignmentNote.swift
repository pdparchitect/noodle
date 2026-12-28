// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import ComputerBridge
import Foundation

/// What a bot is told when someone gives it computers or browsers, or takes them away. Its instructions change with
/// them, but a bot between turns would not know to look, nor that what it was waiting for has come; every host, the
/// Mac and each Hub, wakes it with this.
public enum ToolAssignmentNote {
    /// Nil when the bot has the same computers as before. `had` and `has` are the bot's computers, `listed` those
    /// Noodle Computer lists now and then those it did before, each named as it is first. One taken that is no
    /// longer listed is named by its ID, which the bot already knows, so a computer is not described to a bot beyond
    /// what it had.
    public static func computers(had: Set<UUID>, has: Set<UUID>, listed: [RemoteComputer]) -> String? {
        let listed = unique(listed, id: \.id), taken = had.subtracting(has)
        return note(given: listed.filter { has.contains($0.id) && !had.contains($0.id) }.map { "\($0.name) (\($0.kind))" },
                    taken: names(of: taken, listed.map { (id: $0.id, name: $0.name) }),
                    one: "computer", many: "computers", skill: "computer")
    }

    /// Nil when the bot has the same browsers as before. As for computers, one taken that is no longer listed is
    /// named by its ID.
    public static func browsers(had: Set<UUID>, has: Set<UUID>, listed: [RemoteBrowser]) -> String? {
        let listed = unique(listed, id: \.id), taken = had.subtracting(has)
        return note(given: listed.filter { has.contains($0.id) && !had.contains($0.id) }.map(\.name),
                    taken: names(of: taken, listed.map { (id: $0.id, name: $0.name) }),
                    one: "browser", many: "browsers", skill: "browser")
    }

    /// The names of those taken that are listed, in their order, then the IDs of the others.
    private static func names(of taken: Set<UUID>, _ listed: [(id: UUID, name: String)]) -> [String] {
        let named = listed.filter { taken.contains($0.id) }
        return named.map(\.name) + taken.subtracting(named.map(\.id)).map(\.uuidString).sorted()
    }

    private static func unique<Item>(_ items: [Item], id: (Item) -> UUID) -> [Item] {
        var seen: Set<UUID> = []
        return items.filter { seen.insert(id($0)).inserted }
    }

    private static func note(given: [String], taken: [String], one: String, many: String, skill: String) -> String? {
        guard !given.isEmpty || !taken.isEmpty else { return nil }
        var sentences: [String] = []
        if !given.isEmpty {
            sentences.append("You were given the \(given.count == 1 ? one : many) \(list(given)). "
                             + "Read .agents/skills/\(skill)/SKILL.md for how to use \(given.count == 1 ? "it" : "them").")
        }
        if !taken.isEmpty {
            sentences.append("You no longer have the \(taken.count == 1 ? one : many) \(list(taken)); stop using \(taken.count == 1 ? "it" : "them").")
        }
        sentences.append("If you were waiting for this, carry on with that work. Otherwise finish silently.")
        return sentences.joined(separator: " ")
    }

    private static func list(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}
