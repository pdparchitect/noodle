// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NoodleRuntime
@testable import NoodleCore

final class UsageReportTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// Wednesday 24 September 2026, mid-afternoon.
    private let now = Date(timeIntervalSince1970: 1_790_258_400)

    private func day(_ offset: Int, _ name: String, tokens: Int, cost: Double? = nil,
                     harness: String = "claude-code", model: String = "claude-opus-5-5") -> UsageDay {
        UsageDay(day: calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!,
                 agentID: UUID(), agentName: name, harness: harness, model: model,
                 tokens: UsageTokens(input: tokens), costUSD: cost)
    }

    func testRangesEndTomorrowAndCoverWholeDaysOrMonths() {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        XCTAssertEqual(UsageReport.range(.week, now: now, calendar: calendar),
                       calendar.date(byAdding: .day, value: -6, to: today)!..<tomorrow)
        XCTAssertEqual(UsageReport.range(.month, now: now, calendar: calendar).lowerBound,
                       calendar.date(byAdding: .day, value: -29, to: today)!)
        XCTAssertEqual(UsageReport.range(.year, now: now, calendar: calendar).lowerBound,
                       calendar.date(from: DateComponents(year: 2025, month: 10, day: 1))!)
    }

    /// Today counts as one of the period's days.
    func testDailyAverageDividesByEveryDayInThePeriod() {
        let days = (0..<7).map { day($0, "Ada", tokens: 100, cost: 0.7) }
        let tokens = UsageReport(days: days, span: .week, grouping: .agent, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(tokens.dailyAverage, 100)
        let cost = UsageReport(days: days, span: .week, grouping: .agent, metric: .cost, now: now, calendar: calendar)
        XCTAssertEqual(cost.dailyAverage, 0.7, accuracy: 0.000_001)
    }

    func testSmallestGroupsFoldIntoOtherAndTiesAreOrderedByName() {
        var days = ["Hal", "Gus", "Fay", "Eve", "Dan", "Cy", "Bo"].map { day(0, $0, tokens: 100) }
        days += [day(0, "Zed", tokens: 1), day(1, "Ann", tokens: 1)]
        let report = UsageReport(days: days, span: .week, grouping: .agent, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(report.rows.map(\.group), ["Bo", "Cy", "Dan", "Eve", "Fay", "Gus", "Hal", "Ann", "Zed"])
        XCTAssertEqual(report.groups, ["Bo", "Cy", "Dan", "Eve", "Fay", "Gus", "Hal", UsageReport.otherGroup])
        let today = calendar.startOfDay(for: now)
        XCTAssertEqual(report.bars.filter { $0.group == UsageReport.otherGroup }.map(\.value), [1, 1])
        XCTAssertEqual(report.bars.filter { $0.bucket == today }.map(\.group), ["Bo", "Cy", "Dan", "Eve", "Fay", "Gus", "Hal", "Other"])
        XCTAssertEqual(report.share(of: report.rows[0])!, 100.0 / 702, accuracy: 0.000_001)
    }

    func testYearBucketsByMonthAndLabelsHarnessesAndModels() {
        let days = [day(0, "Ada", tokens: 10, cost: 0.5, harness: "codex", model: ""),
                    day(1, "Ada", tokens: 20, harness: "codex", model: ""),
                    day(40, "Ada", tokens: 5, harness: "grok-build", model: "grok-4.7")]
        let byHarness = UsageReport(days: days, span: .year, grouping: .harness, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(byHarness.groups, ["Codex", "Grok Build"])
        let september = calendar.date(from: DateComponents(year: 2026, month: 9, day: 1))!
        XCTAssertEqual(byHarness.bars.first { $0.bucket == september }, .init(bucket: september, group: "Codex", value: 30))
        XCTAssertEqual(byHarness.rows.first { $0.group == "Grok Build" }?.cost, nil)
        XCTAssertEqual(byHarness.cost, 0.5)
        let byModel = UsageReport(days: days, span: .year, grouping: .model, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(byModel.groups, ["Default Model", "grok-4.7"])
    }

    func testBotsSharingANameStayApart() {
        var first = day(0, "Ada", tokens: 10), second = day(0, "Ada", tokens: 20), again = day(1, "Ada", tokens: 5)
        first.agentID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        second.agentID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        again.agentID = first.agentID
        let report = UsageReport(days: [second, first, again], span: .week, grouping: .agent, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(report.rows.map(\.group), ["Ada (2)", "Ada"])
        XCTAssertEqual(report.rows.map(\.tokens.total), [20, 15])
    }

    func testBotRowsCarryTheBotSoItsPictureCanOpenItsProfile() {
        let ada = day(0, "Ada", tokens: 10), again = day(1, "Ada", tokens: 5)
        var both = again
        both.agentID = ada.agentID
        let bots = UsageReport(days: [ada, both], span: .week, grouping: .agent, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(bots.rows.map(\.agentID), [ada.agentID])
        let harnesses = UsageReport(days: [ada, both], span: .week, grouping: .harness, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(harnesses.rows.map(\.agentID), [nil])
    }

    func testCacheHitsAreTheShareOfInputReadFromTheCache() {
        var cached = day(0, "Ada", tokens: 20)
        cached.tokens = UsageTokens(input: 20, output: 500, cacheRead: 70, cacheWrite: 10)
        let report = UsageReport(days: [cached], span: .week, grouping: .agent, metric: .tokens, now: now, calendar: calendar)
        XCTAssertEqual(report.cacheHitRate, 0.7, accuracy: 0.000_001)
    }

    /// Usage counts for whoever owned the bot when it was used. Records from before owners were kept
    /// count for the bot's owner now; deleted bots and people who left the Hub show as Unknown.
    func testUsersGroupByOwnerAndUnknownCoversDeletedBotsAndPeople() {
        let ada = UUID(), grace = UUID(), gone = UUID()
        let kept = UUID(), deleted = UUID()
        var recorded = day(0, "Kai", tokens: 10), old = day(0, "Kai", tokens: 20), lost = day(0, "Old", tokens: 5)
        var left = day(1, "Moe", tokens: 7), graces = day(1, "Max", tokens: 30)
        recorded.agentID = kept; recorded.owner = ada
        old.agentID = kept
        lost.agentID = deleted
        left.owner = gone
        graces.owner = grace
        let people = UsagePeople(names: [ada: "Ada", grace: "Grace"], botOwners: [kept: ada])
        let days = [recorded, old, lost, left, graces]
        let report = UsageReport(days: days, span: .week, grouping: .user, metric: .tokens, now: now,
                                 people: people, calendar: calendar)
        XCTAssertEqual(report.rows.map(\.group), ["Ada", "Grace", "Unknown"])
        XCTAssertEqual(report.rows.map(\.tokens.total), [30, 30, 12])
        XCTAssertEqual(people.users.map(\.name), ["Ada", "Grace"])
    }

    func testUserFilterKeepsOnePersonsOrTheUnknownUsage() {
        let ada = UUID(), bot = UUID()
        var mine = day(0, "Kai", tokens: 10), old = day(0, "Kai", tokens: 20), other = day(0, "Moe", tokens: 5)
        mine.owner = ada
        old.agentID = bot
        other.owner = UUID()
        let people = UsagePeople(names: [ada: "Ada"], botOwners: [bot: ada])
        let days = [mine, old, other]
        let adas = UsageReport(days: days, span: .week, grouping: .agent, metric: .tokens, now: now,
                               user: .user(ada), people: people, calendar: calendar)
        XCTAssertEqual(adas.tokens.total, 30)
        XCTAssertEqual(adas.rows.count, 2)
        let unknown = UsageReport(days: days, span: .week, grouping: .agent, metric: .tokens, now: now,
                                  user: .unknown, people: people, calendar: calendar)
        XCTAssertEqual(unknown.rows.map(\.group), ["Moe"])
        let everyone = UsageReport(days: days, span: .week, grouping: .agent, metric: .tokens, now: now,
                                   people: people, calendar: calendar)
        XCTAssertEqual(everyone.tokens.total, 35)
    }

    /// Each login counts apart, the default one included; a deleted profile's and records from before profiles were
    /// kept still count, under a name that says so.
    func testProfilesGroupByLoginWithTheDefaultNamedAndRemovedOrUnrecordedOnesKept() {
        let work = UUID()
        var standard = day(0, "Ada", tokens: 10), worked = day(0, "Ada", tokens: 20), gone = day(1, "Bo", tokens: 5)
        let early = day(1, "Bo", tokens: 3)
        var codex = day(0, "Cy", tokens: 7, harness: "codex")
        standard.profile = HarnessProfileStore.defaultID(.claudeCode)
        worked.profile = work
        gone.profile = UUID()
        codex.profile = HarnessProfileStore.defaultID(.codex)
        let report = UsageReport(days: [standard, worked, gone, early, codex], span: .week, grouping: .profile, metric: .tokens,
                                 now: now, profiles: [work: "Work"], calendar: calendar)
        XCTAssertEqual(report.rows.map(\.group), ["Claude Code · Work", "Claude Code · Default", "Codex · Default",
                                                  "Claude Code · Removed Profile", "Claude Code · Earlier Records"])
        XCTAssertEqual(report.rows.map(\.tokens.total), [20, 10, 7, 5, 3])
    }

    func testPeopleSharingANameStayApart() {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let people = UsagePeople(names: [second: "Sam", first: "Sam"])
        XCTAssertEqual(people.users.map(\.name), ["Sam", "Sam (2)"])
        XCTAssertEqual(people.users.map(\.id), [first, second])
    }

    /// Tasks are ranked by how many were completed. Averages leave out days from before tasks were kept, whose tokens
    /// would otherwise count against tasks nobody recorded.
    func testTasksRankBotsAndAverageOnlyOverDaysThatKeptThem() {
        var ada = day(0, "Ada", tokens: 100, cost: 1), bo = day(0, "Bo", tokens: 900)
        let early = day(3, "Cy", tokens: 5_000, cost: 9)
        ada.tasks = 4
        bo.tasks = 1
        let report = UsageReport(days: [ada, bo, early], span: .week, grouping: .agent, metric: .tasks, now: now, calendar: calendar)
        XCTAssertEqual(report.rows.map(\.group), ["Ada", "Bo", "Cy"])
        XCTAssertEqual(report.rows.map(\.tasks), [4, 1, 0])
        XCTAssertEqual(report.tasks, 5)
        XCTAssertEqual(report.rows.map(\.tokensPerTask), [25, 900, nil])
        XCTAssertEqual(report.rows.map(\.costPerTask), [0.25, nil, nil])
        XCTAssertEqual(report.tokensPerTask, 200)
        XCTAssertEqual(report.share(of: report.rows[0]), 0.8)
        XCTAssertEqual(report.dailyAverage, 5.0 / 7, accuracy: 0.001)
        XCTAssertEqual(report.tokens.total, 6_000, "the period's own totals leave nothing out")
    }

    /// A harness that reports no usage still completes tasks, which add no empty row to tokens or cost.
    func testTasksWithoutUsageShowOnlyAmongTasks() {
        var muse = day(0, "Muse", tokens: 0, harness: "muse")
        muse.tasks = 2
        let ada = day(0, "Ada", tokens: 10)
        func rows(_ metric: UsageReport.Metric) -> [String] {
            UsageReport(days: [muse, ada], span: .week, grouping: .agent, metric: metric, now: now, calendar: calendar).rows.map(\.group)
        }
        XCTAssertEqual(rows(.tokens), ["Ada"])
        XCTAssertEqual(rows(.tasks), ["Muse", "Ada"])
    }
}
