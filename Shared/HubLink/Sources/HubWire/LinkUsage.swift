// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What usage to sum: a period, grouped one way, and for an admin, perhaps one person's.
public struct LinkUsageQuery: Codable, Equatable, Sendable {
    public enum Grouping: String, Codable, CaseIterable, Sendable { case bot, person, harness, profile, model }

    public var from: Date
    /// Up to, not including.
    public var to: Date
    public var by: Grouping
    /// One person's, named as typed; only an admin asks for someone's.
    public var person: String?

    public init(from: Date, to: Date, by: Grouping, person: String? = nil) {
        self.from = from; self.to = to; self.by = by; self.person = person
    }
}

/// What usage came to over a period: totals, each group largest first, and each person's standing against their
/// plan's token limit.
public struct LinkUsageSummary: Codable, Equatable, Sendable {
    public struct Tokens: Codable, Equatable, Sendable {
        public var input, output, cacheRead, cacheWrite, total: Int
        public init(input: Int, output: Int, cacheRead: Int, cacheWrite: Int, total: Int) {
            self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.total = total
        }
    }

    public struct Row: Codable, Equatable, Sendable {
        public var name: String
        public var tokens: Tokens
        /// In US dollars, where the harness says.
        public var cost: Double?
        /// Tasks completed.
        public var tasks: Int?
        /// Of all the tokens in the period, from 0 to 1.
        public var share: Double?
        public init(name: String, tokens: Tokens, cost: Double?, tasks: Int? = nil, share: Double?) {
            self.name = name; self.tokens = tokens; self.cost = cost; self.tasks = tasks; self.share = share
        }
    }

    /// How much of their plan's token limit someone has used in its period now.
    public struct Limit: Codable, Equatable, Sendable {
        public var person: String
        public var plan: String
        public var used: Int
        public var limit: Int
        /// Such as week or 2 days.
        public var period: String
        /// While their bots are held for having used it all, until when.
        public var heldUntil: Date?
        public init(person: String, plan: String, used: Int, limit: Int, period: String, heldUntil: Date?) {
            self.person = person; self.plan = plan; self.used = used; self.limit = limit; self.period = period; self.heldUntil = heldUntil
        }
    }

    public var from: Date
    public var to: Date
    public var by: LinkUsageQuery.Grouping
    public var tokens: Tokens
    public var cost: Double?
    public var tasks: Int?
    public var rows: [Row]
    public var limits: [Limit]

    public init(from: Date, to: Date, by: LinkUsageQuery.Grouping, tokens: Tokens, cost: Double?, tasks: Int? = nil,
                rows: [Row], limits: [Limit]) {
        self.from = from; self.to = to; self.by = by; self.tokens = tokens; self.cost = cost; self.tasks = tasks; self.rows = rows; self.limits = limits
    }
}

extension LinkUsageSummary {
    /// A token count as noodlectl and the apps write it: 950, 12k, 4.5M.
    public static func shown(tokens count: Int) -> String {
        switch count {
        case 1_000_000...: String(format: "%.1fM", Double(count) / 1_000_000)
        case 10_000...: "\(count / 1000)k"
        default: "\(count)"
        }
    }

    /// Completed tasks in words, or nil without any.
    public static func shown(tasks count: Int?) -> String? {
        count.flatMap { $0 > 0 ? "\($0) \($0 == 1 ? "task" : "tasks") done" : nil }
    }

    /// A cost in dollars, to the cent.
    public static func shown(cost dollars: Double) -> String { String(format: "$%.2f", dollars) }
}
