// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleRuntime
import Observation

/// Who used up the tokens their plan allows, and until when. Their bots take no new turn until enough
/// of those tokens are older than the plan's period; a turn under way finishes.
@MainActor @Observable public final class HubTokenLimits {
    /// The last verified resumption date for each user who ran out of tokens.
    public private(set) var holds: [UUID: Date] = [:]
    private var awaitingUsage: Set<UUID> = []
    /// Runs when someone runs out of tokens or can use their bots again.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// The time now; tests set their own.
    @ObservationIgnored public var now: () -> Date = Date.init
    @ObservationIgnored private let access: HubAccess
    @ObservationIgnored public let usage: UsageHistory
    @ObservationIgnored private var checked = false
    @ObservationIgnored private var retryAfter: Date?

    public init(access: HubAccess, usage: UsageHistory) {
        self.access = access
        self.usage = usage
    }

    /// The tokens the user's bots used in their plan's period up to now, and that limit, when both are available.
    public func used(by user: HubUser) -> (tokens: Int, limit: HubTokenLimit)? {
        guard let limit = access.tokenLimit(for: user), let rows = try? spending(of: user.id, limit) else { return nil }
        return (rows.reduce(0) { $0 + $1.tokens }, limit)
    }

    /// Works out again who is out of tokens: after a bot used some, or a plan or someone's plan changed.
    public func check() {
        var held: [UUID: Date] = [:]
        var awaiting: Set<UUID> = []
        for user in access.users {
            guard let limit = access.tokenLimit(for: user) else { continue }
            do {
                held[user.id] = Self.resumption(of: try spending(of: user.id, limit), limit: limit)
            } catch {
                held[user.id] = holds[user.id]
                awaiting.insert(user.id)
            }
        }
        defer { checked = true }
        retryAfter = awaiting.isEmpty ? nil : now().addingTimeInterval(60)
        guard held != holds || awaiting != awaitingUsage else { return }
        // Those held when the Hub opens were noted when they ran out.
        for (id, until) in held where holds[id] == nil && checked {
            guard let user = access.users.first(where: { $0.id == id }) else { continue }
            access.note("Paused \(user.name)’s bots until \(until.formatted(date: .abbreviated, time: .shortened)), "
                        + "as they used the tokens their plan allows", about: [id])
        }
        holds = held
        awaitingUsage = awaiting
        onChange?()
    }

    /// Lets go whoever has waited long enough. It only compares dates, so it can run every second.
    public func checkExpired() {
        if let retryAfter {
            if now() >= retryAfter { check() }
        } else if holds.values.contains(where: { $0 <= now() }) {
            check()
        }
    }

    /// A failed read gives no reliable time for the next turn, including on the first check after launch.
    public func verificationWait(for owner: UUID) -> String? {
        awaitingUsage.contains(owner) ? "Waiting for the Hub to read usage history." : nil
    }

    /// Why the user cannot call one of their own bots or have it organize now, or nil when they can.
    public func refusal(for user: HubUser) -> String? {
        if let wait = verificationWait(for: user.id) { return wait }
        guard let until = holds[user.id], let limit = access.tokenLimit(for: user) else { return nil }
        return "You have used the \(limit.tokens.formatted()) tokens your plan allows per \(limit.periodName). "
            + "Your bots can continue \(relative(until))."
    }

    /// Why someone a bot is shared with cannot call it now, or nil when they can.
    public func refusal(forGuestOf bot: String, ownedBy owner: UUID) -> String? {
        if let wait = verificationWait(for: owner) { return wait }
        guard let until = holds[owner] else { return nil }
        return "\(bot) has used the tokens its owner’s plan allows. It can continue \(relative(until))."
    }

    /// What a held bot shows as its status.
    static func status(until: Date) -> String {
        "Token limit reached. Continues \(until.formatted(date: .abbreviated, time: .shortened))."
    }

    private func relative(_ date: Date) -> String { Self.relative(date, to: now()) }

    /// Relative, as the person's device may be in another time zone: "in 5 hours". Linux's
    /// Foundation has only the format style, which rounds the odd minute differently.
    static func relative(_ date: Date, to now: Date) -> String {
        #if canImport(Darwin)
        RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
        #else
        date.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
        #endif
    }

    private func spending(of user: UUID, _ limit: HubTokenLimit) throws -> [UsageSpend] {
        try usage.verifiedSpending(owner: user, after: now().addingTimeInterval(-limit.period))
    }

    /// When the oldest tokens leaving the period take the rest below the limit; nil while already below it.
    static func resumption(of spending: [UsageSpend], limit: HubTokenLimit) -> Date? {
        limit.resumption(of: spending)
    }
}
