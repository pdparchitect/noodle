// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore

/// The people on a Hub, to group and filter its usage by. Noodle has none.
public struct UsagePeople: Equatable, Sendable {
    public struct User: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let name: String
    }

    public static let unknown = "Unknown"

    /// By name; a repeated name gets a number.
    public let users: [User]
    private let labels: [UUID: String]
    private let botOwners: [UUID: UUID]

    /// `botOwners` gives the owner of each bot that still exists.
    public init(names: [UUID: String] = [:], botOwners: [UUID: UUID] = [:]) {
        var labels: [UUID: String] = [:]
        for (name, ids) in Dictionary(grouping: names.keys, by: { names[$0]! }) {
            for (index, id) in ids.sorted(by: { $0.uuidString < $1.uuidString }).enumerated() {
                labels[id] = index == 0 ? name : "\(name) (\(index + 1))"
            }
        }
        self.labels = labels
        self.botOwners = botOwners
        users = labels.map { User(id: $0.key, name: $0.value) }
            .sorted { $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public var isEmpty: Bool { users.isEmpty }

    /// Whose bot it was when it was used. Records from before owners were kept count for the bot's
    /// owner now; a deleted bot's, or one of someone no longer on the Hub, belong to nobody.
    public func owner(of day: UsageDay) -> UUID? {
        guard let owner = day.owner ?? botOwners[day.agentID], labels[owner] != nil else { return nil }
        return owner
    }

    public func label(of day: UsageDay) -> String {
        owner(of: day).flatMap { labels[$0] } ?? Self.unknown
    }
}

/// What a Hub's or Noodle's usage comes to over a period, grouped by bot, person, harness, profile or model, from the
/// ledger's days: what the Usage window shows, what noodlectl usage prints and what the link sends a person.
public struct UsageReport: Sendable {
    public enum Span: String, CaseIterable, Identifiable, Sendable {
        case week = "7 Days", month = "30 Days", year = "12 Months"
        public var id: Self { self }
        public var bucket: Calendar.Component { self == .year ? .month : .day }
    }

    public enum Grouping: String, CaseIterable, Identifiable, Sendable {
        case agent = "Bot", user = "User", harness = "Harness", profile = "Profile", model = "Model"
        public var id: Self { self }
    }

    /// Whose usage a Hub's window shows, when not everyone's.
    public enum UserFilter: Hashable, Sendable {
        case user(UUID)
        case unknown
    }

    public enum Metric: String, CaseIterable, Identifiable, Sendable {
        case tokens = "Tokens", cost = "Cost", tasks = "Tasks", disk = "Disk"
        public var id: Self { self }
    }

    public struct Bar: Identifiable, Equatable, Sendable {
        public let bucket: Date
        public let group: String
        public let value: Double
        public var id: String { "\(bucket.timeIntervalSince1970)|\(group)" }
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let group: String
        public let tokens: UsageTokens
        public let cost: Double?
        /// Tasks completed.
        public let tasks: Int
        /// What a completed task took on average, from the days that kept tasks; nil without any.
        public let tokensPerTask: Int?
        public let costPerTask: Double?
        /// The bot, when grouped by bot.
        public var agentID: UUID?
        public var id: String { group }
    }

    public static let otherGroup = "Other"
    /// Groups past this many fold into Other in the chart.
    public static let colorCount = 7

    public let metric: Metric
    public let rows: [Row]
    /// Chart series in legend order: the largest groups by name, then Other.
    public let groups: [String]
    public let bars: [Bar]
    public let tokens: UsageTokens
    public let cost: Double?
    /// Tasks completed, and what one took on average, as in a row.
    public let tasks: Int
    public let tokensPerTask: Int?
    public let costPerTask: Double?
    public let cacheHitRate: Double
    public let dailyAverage: Double

    public static func range(_ span: Span, now: Date, calendar: Calendar = .current) -> Range<Date> {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        switch span {
        case .week: return calendar.date(byAdding: .day, value: -6, to: today)!..<tomorrow
        case .month: return calendar.date(byAdding: .day, value: -29, to: today)!..<tomorrow
        case .year:
            let month = calendar.dateInterval(of: .month, for: today)!.start
            return calendar.date(byAdding: .month, value: -11, to: month)!..<tomorrow
        }
    }

    /// `profiles` names the harness profiles that still exist.
    public init(days: [UsageDay], span: Span, grouping: Grouping, metric: Metric, now: Date,
                user: UserFilter? = nil, people: UsagePeople = UsagePeople(), profiles: [UUID: String] = [:],
                calendar: Calendar = .current) {
        self.init(days: days, range: Self.range(span, now: now, calendar: calendar), bucket: span.bucket, grouping: grouping,
                  metric: metric, user: user, people: people, profiles: profiles, calendar: calendar)
    }

    /// Over any `range`, its chart's bars a `bucket` each, such as a day.
    public init(days: [UsageDay], range: Range<Date>, bucket: Calendar.Component, grouping: Grouping, metric: Metric,
                user: UserFilter? = nil, people: UsagePeople = UsagePeople(), profiles: [UUID: String] = [:],
                calendar: Calendar = .current) {
        self.metric = metric
        let days = days.filter { day in
            guard range.contains(day.day) else { return false }
            // A harness that reports no usage completes tasks too, which are no row of tokens or cost.
            if metric != .tasks, day.tasks ?? 0 > 0, day.tokens.total == 0, day.costUSD == nil { return false }
            return switch user {
            case nil: true
            case .user(let id): people.owner(of: day) == id
            case .unknown: people.owner(of: day) == nil
            }
        }
        // Bots are told apart by ID; a repeated name gets a number.
        var botLabels: [UUID: String] = [:]
        for (name, ids) in Dictionary(grouping: Set(days.map(\.agentID)), by: { id in days.first { $0.agentID == id }!.agentName }) {
            for (index, id) in ids.sorted(by: { $0.uuidString < $1.uuidString }).enumerated() {
                botLabels[id] = index == 0 ? name : "\(name) (\(index + 1))"
            }
        }
        func harness(_ day: UsageDay) -> String {
            HarnessProvider(rawValue: day.harness)?.displayName ?? day.harness
        }
        // Records from before profiles were kept cannot say which login they used, so they are not counted as Default.
        func profile(_ day: UsageDay) -> String {
            let name = switch day.profile {
            case nil: "Earlier Records"
            case let id? where HarnessProvider(rawValue: day.harness).map(HarnessProfileStore.defaultID) == id: "Default"
            case let id?: profiles[id] ?? "Removed Profile"
            }
            return "\(harness(day)) · \(name)"
        }
        func group(_ day: UsageDay) -> String {
            switch grouping {
            case .agent: botLabels[day.agentID] ?? day.agentName
            case .user: people.label(of: day)
            case .harness: harness(day)
            case .profile: profile(day)
            case .model: day.model.isEmpty ? "Default Model" : day.model
            }
        }
        func sumCost(_ days: [UsageDay]) -> Double? {
            let costs = days.compactMap(\.costUSD)
            return costs.isEmpty ? nil : costs.reduce(0, +)
        }
        func sum(_ days: [UsageDay], group: String = "", agentID: UUID? = nil) -> Row {
            let tasks = days.reduce(0) { $0 + ($1.tasks ?? 0) }
            let kept = days.filter { $0.tasks != nil }
            return Row(group: group, tokens: days.reduce(UsageTokens()) { $0 + $1.tokens }, cost: sumCost(days), tasks: tasks,
                       tokensPerTask: tasks > 0 ? kept.reduce(0) { $0 + $1.tokens.total } / tasks : nil,
                       costPerTask: tasks > 0 ? sumCost(kept).map { $0 / Double(tasks) } : nil, agentID: agentID)
        }
        rows = Dictionary(grouping: days, by: group).map { group, days in
            sum(days, group: group, agentID: grouping == .agent ? days.first?.agentID : nil)
        }
        .sorted { (Self.value(of: $0, metric), $1.group) > (Self.value(of: $1, metric), $0.group) }
        // Hues go in name order so a new period or measure does not repaint a
        // group just because its rank changed.
        let named = rows.prefix(Self.colorCount).map(\.group).sorted()
        groups = rows.count > Self.colorCount ? named + [Self.otherGroup] : named
        var sums: [Date: [String: Double]] = [:]
        for day in days {
            let bucket = calendar.dateInterval(of: bucket, for: day.day)?.start ?? day.day
            let name = named.contains(group(day)) ? group(day) : Self.otherGroup
            sums[bucket, default: [:]][name, default: 0] += Self.value(of: sum([day]), metric)
        }
        let order = groups
        bars = sums.flatMap { bucket, values in values.map { Bar(bucket: bucket, group: $0.key, value: $0.value) } }
            .sorted { ($0.bucket, order.firstIndex(of: $0.group) ?? 0) < ($1.bucket, order.firstIndex(of: $1.group) ?? 0) }
        let total = sum(days)
        (tokens, cost) = (total.tokens, total.cost)
        (tasks, tokensPerTask, costPerTask) = (total.tasks, total.tokensPerTask, total.costPerTask)
        cacheHitRate = tokens.promptTotal > 0 ? Double(tokens.cacheRead) / Double(tokens.promptTotal) : 0
        let dayCount = max(1, calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day ?? 1)
        dailyAverage = Self.value(of: total, metric) / Double(dayCount)
    }

    public func share(of row: Row) -> Double? {
        let total = rows.reduce(0) { $0 + Self.value(of: $1, metric) }
        return total > 0 ? Self.value(of: row, metric) / total : nil
    }

    private static func value(of row: Row, _ metric: Metric) -> Double {
        switch metric {
        case .cost: row.cost ?? 0
        case .tasks: Double(row.tasks)
        case .tokens, .disk: Double(row.tokens.total)
        }
    }
}
