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

/// A bot as an app lists it: one of its own, or one a Hub told it of.
public protocol SuspendableBot {
    var archivedAt: Date? { get }
    var suspendedUntil: Date? { get }
}

extension LinkBot: SuspendableBot {}

/// What Suspend All Bots in Group does, in every app. Given are the group's bots the device may suspend.
public enum GroupSuspension {
    /// The bots to change. Archived ones are left out. Suspending until a date leaves a bot suspended until someone
    /// unsuspends it as it is; unsuspending (nil) takes the suspended ones.
    public static func changed<Bot: SuspendableBot>(_ bots: [Bot], until: Date?, now: Date = Date()) -> [Bot] {
        bots.filter { bot in
            guard bot.archivedAt == nil else { return false }
            return until == nil ? isSuspended(bot, at: now) : bot.suspendedUntil.map { $0 < .distantFuture } ?? true
        }
    }

    /// Whether the group offers Unsuspend All Bots in Group rather than Suspend: each of them, archived ones aside,
    /// is suspended.
    public static func isComplete<Bot: SuspendableBot>(_ bots: [Bot], now: Date = Date()) -> Bool {
        let kept = bots.filter { $0.archivedAt == nil }
        return !kept.isEmpty && kept.allSatisfy { isSuspended($0, at: now) }
    }

    private static func isSuspended(_ bot: some SuspendableBot, at now: Date) -> Bool { bot.suspendedUntil.map { $0 > now } ?? false }
}
