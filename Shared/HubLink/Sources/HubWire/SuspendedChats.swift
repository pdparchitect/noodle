// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A device-local list preference. Never remove a chat from search, its space or its pins.
public enum SuspendedChats {
    public static let key = "Noodle.hideSuspendedBots"

    public static func hides(_ suspended: Bool, enabled: Bool, unread: Bool, searching: Bool = false) -> Bool {
        enabled && suspended && !unread && !searching
    }

    /// Unknown members might still be active. Archived members no longer participate.
    public static func allSuspended<Member>(_ members: [Member], expected: Int,
                                            archived: (Member) -> Bool, indefinitely: (Member) -> Bool) -> Bool {
        guard members.count == expected else { return false }
        var found = false
        for member in members where !archived(member) {
            guard indefinitely(member) else { return false }
            found = true
        }
        return found
    }

    public static func allSuspended(in group: LinkGroup, members: [LinkBot]) -> Bool {
        guard group.hostedMembers?.isEmpty != false else { return false }
        return allSuspended(members, expected: group.draft.botIDs.count,
                            archived: { $0.archivedAt != nil }, indefinitely: \.isSuspendedIndefinitely)
    }
}
