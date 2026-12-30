// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubWire
import NoodleRuntime

/// `noodlectl usage …`: what the server's bots used over a period, and who used it, summed by the same report Noodle
/// Hub's Usage window shows, with each person's standing against their plan's token limit.
public enum ServerUsageCommand {
    public static let usage = """
      usage                                 What the server's bots used, largest first, and each plan's token limit.
                                            --period day|week|month  Today, the last 7 days (the default) or 30.
                                            --from <date> --to <date>  Days such as 2026-11-01, both included.
                                            --by person|bot|harness|profile|model  Grouped this way (person by default).
                                            --person <name>  Only their bots.
    """

    public static func run(_ arguments: [String], socket: URL, now: Date = Date(), calendar: Calendar = .current,
                           say: (String) -> Void = { print($0) }, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        AdminCommandLine.run(socket: socket, say: say, complain: complain,
                             parse: { try parse(arguments, now: now, calendar: calendar) },
                             render: { $0.usage.map { text($0, calendar: calendar) } })
    }

    static func parse(_ arguments: [String], now: Date, calendar: Calendar) throws -> HubAdminCommand {
        var words = AdminWords(["show"] + arguments, command: "usage")
        let period = try words.option("--period"), from = try words.option("--from"), to = try words.option("--to")
        let by = try words.option("--by"), person = try words.option("--person")
        _ = try words.exactly(0, "[--period day|week|month] [--from <date> --to <date>] [--by person|bot|harness|profile|model] [--person <name>]")
        let range: Range<Date>
        if from != nil || to != nil {
            guard period == nil else { throw AdminWords.Usage("Give --period, or --from and --to, not both.") }
            guard let from, let to else { throw AdminWords.Usage("Give both --from and --to, such as --from 2026-11-01 --to 2026-11-30.") }
            let start = try day(from, calendar: calendar), end = try day(to, calendar: calendar)
            guard start <= end else { throw AdminWords.Usage("--to is before --from.") }
            range = start..<calendar.date(byAdding: .day, value: 1, to: end)!
        } else {
            let today = calendar.startOfDay(for: now)
            switch period ?? "week" {
            case "day": range = today..<calendar.date(byAdding: .day, value: 1, to: today)!
            case "week": range = UsageReport.range(.week, now: now, calendar: calendar)
            case "month": range = UsageReport.range(.month, now: now, calendar: calendar)
            default: throw AdminWords.Usage("--period is day, week or month.")
            }
        }
        let grouping = try words.choice(by ?? "person", Dictionary(uniqueKeysWithValues: LinkUsageQuery.Grouping.allCases.map { ($0.rawValue, $0) }),
                                        "--by person|bot|harness|profile|model")
        return .usage(LinkUsageQuery(from: range.lowerBound, to: range.upperBound, by: grouping, person: person))
    }

    private static func day(_ text: String, calendar: Calendar) throws -> Date {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            throw AdminWords.Usage("\(text) is not a day such as 2026-11-01.")
        }
        return date
    }

    /// The summary as a person reads it.
    static func text(_ summary: LinkUsageSummary, calendar: Calendar) -> String {
        let last = calendar.date(byAdding: .day, value: -1, to: summary.to) ?? summary.to
        let days = summary.from == calendar.startOfDay(for: last) ? day(summary.from, calendar) : "\(day(summary.from, calendar)) to \(day(last, calendar))"
        var lines = ["\(days): \(tokens(summary.tokens.total)) tokens" + (summary.cost.map { ", \(cost($0))" } ?? "")
            + (LinkUsageSummary.shown(tasks: summary.tasks).map { ", \($0)" } ?? "") + "."]
        if summary.rows.isEmpty {
            lines.append("No bot used any.")
        } else {
            lines.append("")
            lines.append(AdminCommandLine.table(summary.rows.map { row in
                [row.name, tokens(row.tokens.total), row.share.map { "\(Int(($0 * 100).rounded()))%" } ?? "", row.cost.map(cost) ?? "",
                 LinkUsageSummary.shown(tasks: row.tasks) ?? ""]
            }))
        }
        if !summary.limits.isEmpty {
            lines += ["", "Plans' token limits:"]
            lines.append(AdminCommandLine.table(summary.limits.map { limit in
                ["  \(limit.person)", limit.plan, "\(tokens(limit.used)) of \(tokens(limit.limit)) per \(limit.period)",
                 limit.heldUntil.map { "held until \(moment($0, calendar))" } ?? ""]
            }))
        }
        return lines.joined(separator: "\n")
    }

    static func tokens(_ count: Int) -> String { LinkUsageSummary.shown(tokens: count) }

    private static func cost(_ dollars: Double) -> String { LinkUsageSummary.shown(cost: dollars) }

    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: date)
    }

    private static func moment(_ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE d MMM HH:mm"
        return formatter.string(from: date)
    }
}
