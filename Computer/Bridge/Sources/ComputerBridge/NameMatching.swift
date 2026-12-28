// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Something named however it was typed: a computer, a person, a bot. One rule for Noodle Computer's tools on every system and for the Hub: a
/// name typed on a Mac or a phone has typographic apostrophes and quotes (James’s), which a terminal does not type.
public enum NameMatching {
    /// Whether two names are the same, whatever case or kind of apostrophe and quote they were typed with.
    public static func same(_ one: String, _ other: String) -> Bool {
        func plain(_ name: String) -> String {
            name.replacingOccurrences(of: "[’‘ʼ´`]", with: "'", options: .regularExpression)
                .replacingOccurrences(of: "[“”]", with: "\"", options: .regularExpression)
        }
        return plain(one).caseInsensitiveCompare(plain(other)) == .orderedSame
    }

    /// The ones of `items` that `typed` names: the one with that ID, or every one with that name, for the caller to
    /// say when there is none, or more than one.
    public static func matches<Item>(_ items: [Item], named typed: String, id: (Item) -> UUID, name: (Item) -> String) -> [Item] {
        if let wanted = UUID(uuidString: typed), let found = items.first(where: { id($0) == wanted }) { return [found] }
        return items.filter { same(name($0), typed) }
    }
}
