// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Groups on a bot's card. The host supplies only the person's own visible groups
/// in the bot's ID space, never the bot's view of other people's conversations.
public enum ProfileGroups {
    public static func list<Group: Identifiable>(
        for bot: UUID, in groups: [Group], members: (Group) -> [UUID],
        archivedAt: (Group) -> Date?, lastMessageDate: (Group) -> Date
    ) -> [Group] where Group.ID == UUID {
        groups.filter { archivedAt($0) == nil && members($0).contains(bot) }
            .map { (group: $0, date: lastMessageDate($0)) }
            .sorted { a, b in
                if a.date != b.date { return a.date > b.date }
                return a.group.id.uuidString < b.group.id.uuidString
            }
            .map(\.group)
    }

    public static func showsInline(count: Int) -> Bool { (1...3).contains(count) }
}
