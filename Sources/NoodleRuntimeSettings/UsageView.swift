// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Charts
import NoodleCore
import NoodleRuntime
import SwiftUI

/// The Usage window's reports, read and summed off the main thread and kept per choice: a choice seen before shows
/// again at once, and the last report stays on screen while the next is made. New usage, or a new day, starts over.
@MainActor
@Observable
final class UsageReports {
    struct Choice: Hashable, Sendable {
        let span: UsageReport.Span
        let agentID: UUID?
        let grouping: UsageReport.Grouping
        let metric: UsageReport.Metric
        let user: UsageReport.UserFilter?
        let profiles: [UUID: String]
    }

    /// A report and the choice it answers, told apart from others by `id` without comparing their contents.
    struct Shown: Equatable {
        let id: Int
        let choice: Choice
        let report: UsageReport

        static func == (lhs: Shown, rhs: Shown) -> Bool { lhs.id == rhs.id }
    }

    private(set) var shown: Shown?
    /// Set once a report has taken long enough to say so; one that comes within a moment shows without a sign of waiting.
    private(set) var waiting = false
    @ObservationIgnored private(set) var builds = 0
    @ObservationIgnored private var pending: Int?
    @ObservationIgnored private var revision: Int?
    @ObservationIgnored private var today: Date?
    @ObservationIgnored private var days: [PeriodKey: [UsageDay]] = [:]
    @ObservationIgnored private var reports: [Choice: Shown] = [:]

    private struct PeriodKey: Hashable {
        let span: UsageReport.Span
        let agentID: UUID?
    }

    /// The report kept for `choice`, so the window can draw it in the same pass that asks for it.
    func kept(_ choice: Choice, revision: Int) -> Shown? {
        revision == self.revision && Calendar.current.startOfDay(for: Date()) == today ? reports[choice] : nil
    }

    func show(_ choice: Choice, history: UsageHistory, people: UsagePeople) async {
        let now = Date()
        let today = Calendar.current.startOfDay(for: now)
        if history.revision != revision || today != self.today {
            (revision, self.today, days, reports) = (history.revision, today, [:], [:])
        }
        if let kept = reports[choice] { return finish(kept) }
        builds += 1
        let build = builds
        pending = build
        let timer = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled, pending == build { waiting = true }
        }
        defer { timer.cancel() }
        // A newer choice or record started another; an answer from before it is already out of date.
        func current() -> Bool { !Task.isCancelled && revision == history.revision && self.today == today }
        let period = PeriodKey(span: choice.span, agentID: choice.agentID)
        let loaded: [UsageDay]
        if let cached = days[period] {
            loaded = cached
        } else {
            let range = UsageReport.range(choice.span, now: now)
            loaded = await history.loadDays(from: range.lowerBound, to: range.upperBound, agentID: choice.agentID)
            guard current() else { return }
            days[period] = loaded
        }
        let report = await Task.detached(priority: .userInitiated) {
            UsageReport(days: loaded, span: choice.span, grouping: choice.grouping, metric: choice.metric, now: now,
                        user: choice.user, people: people, profiles: choice.profiles)
        }.value
        guard current() else { return }
        let shown = Shown(id: build, choice: choice, report: report)
        reports[choice] = shown
        finish(shown)
    }

    /// Observers hear only of real changes: a report shown again would otherwise redraw the window for nothing.
    private func finish(_ shown: Shown) {
        pending = nil
        if self.shown != shown { self.shown = shown }
        if waiting { waiting = false }
    }
}

/// A disk measurement as slices of one pie, largest first.
struct StorageReport {
    enum Grouping: String, CaseIterable, Identifiable {
        case kind = "Kind", bot = "Bot"
        var id: Self { self }
    }

    struct Row: Identifiable, Equatable {
        let group: String
        let bytes: Int64
        /// The bot, when grouped by bot and it still exists.
        var agentID: UUID?
        var id: String { group }
    }

    static let removedBots = "Removed Bots"

    let rows: [Row]
    /// Pie slices in legend order: the largest groups by name, then Other.
    let groups: [String]
    let slices: [Row]
    let total: Int64

    /// `bots` names the bots that still exist; folders of any other bot count together.
    init(snapshot: StorageSnapshot, grouping: Grouping, bots: [UUID: String]) {
        var sums: [String: Int64] = [:]
        var agentIDs: [String: UUID] = [:]
        switch grouping {
        case .kind:
            for (kind, bytes) in snapshot.kinds { sums[kind.rawValue, default: 0] += bytes }
        case .bot:
            var labels: [UUID: String] = [:]
            for (name, ids) in Dictionary(grouping: bots.keys, by: { bots[$0]! }) {
                for (index, id) in ids.sorted(by: { $0.uuidString < $1.uuidString }).enumerated() {
                    labels[id] = index == 0 ? name : "\(name) (\(index + 1))"
                }
            }
            for (id, bytes) in snapshot.bots { sums[labels[id] ?? Self.removedBots, default: 0] += bytes }
            for (id, label) in labels { agentIDs[label] = id }
        }
        rows = sums.filter { $0.value > 0 }.map { Row(group: $0.key, bytes: $0.value, agentID: agentIDs[$0.key]) }
            .sorted { ($0.bytes, $1.group) > ($1.bytes, $0.group) }
        let named = rows.prefix(UsageReport.colorCount).map(\.group).sorted()
        groups = rows.count > UsageReport.colorCount ? named + [UsageReport.otherGroup] : named
        let rest = rows.dropFirst(UsageReport.colorCount).reduce(0) { $0 + $1.bytes }
        let rows = rows
        slices = groups.map { group in
            group == UsageReport.otherGroup ? Row(group: group, bytes: rest) : rows.first { $0.group == group }!
        }
        total = rows.reduce(0) { $0 + $1.bytes }
    }

    func share(of row: Row) -> Double? {
        total > 0 ? Double(row.bytes) / Double(total) : nil
    }

    /// A figure over the pie: None for a kind with nothing on disk, such as Harnesses while every harness is the
    /// person's own, rather than Zero kB, which reads as a measurement that failed.
    static func summaryText(_ bytes: Int64) -> String {
        bytes > 0 ? bytes.formatted(.byteCount(style: .file)) : "None"
    }
}

/// Token use and cost per bot, harness and model, for Noodle and Noodle Hub, and per user on a Hub.
public struct UsageView: View {
    public static let windowID = "usage"
    /// Wide enough for every control in its toolbar, the Period and Measure segments included, so none hides in the
    /// toolbar's overflow menu; each app's Usage window opens at this size.
    public static let defaultSize = CGSize(width: 1180, height: 680)

    let history: UsageHistory
    let agents: [AgentRecord]
    let people: UsagePeople
    let profiles: [HarnessProfile]
    let storage: StorageUsage?
    let cleanUpSessions: (@MainActor () async -> Void)?
    let profileButton: (@MainActor (AgentRecord) -> AnyView)?
    @State private var span = UsageReport.Span.month
    @State private var grouping = UsageReport.Grouping.agent
    @State private var user: UsageReport.UserFilter?
    @State private var metric = UsageReport.Metric.tokens
    @State private var storageGrouping = StorageReport.Grouping.kind
    /// Read only while the window is on screen: SwiftUI keeps a closed window alive to reopen it.
    @State private var reports = UsageReports()
    @State private var visible = false
    @State private var cleaningUp = false

    /// `people` adds grouping and filtering by user, on a Hub; `profiles` names the harness profiles that still exist;
    /// `storage` adds the Disk measure, and
    /// `cleanUpSessions` a button there deleting bots' old harness sessions; `profileButton` is a bot's small
    /// picture in its row, opening its profile.
    public init(history: UsageHistory, agents: [AgentRecord], people: UsagePeople = UsagePeople(), profiles: [HarnessProfile],
                storage: StorageUsage? = nil,
                cleanUpSessions: (@MainActor () async -> Void)? = nil, profileButton: (@MainActor (AgentRecord) -> AnyView)? = nil) {
        self.history = history
        self.agents = agents
        self.people = people
        self.profiles = profiles
        self.storage = storage
        self.cleanUpSessions = cleanUpSessions
        self.profileButton = profileButton
    }

    /// The bot a row stands for, as the app has it now, so its picture follows a change.
    private var agentsByID: [UUID: AgentRecord] {
        Dictionary(agents.map { ($0.id, $0) }) { first, _ in first }
    }

    public var body: some View {
        Group {
            if metric == .disk, let storage {
                disk(storage)
            } else {
                ledger()
            }
        }
        .frame(minWidth: people.isEmpty ? 1020 : 1160, minHeight: 560)
        .background(WindowVisibilityObserver { visible = $0 })
        // Each time the Disk measure comes on screen, measure again behind the last result.
        .task(id: visible && metric == .disk) {
            if visible, metric == .disk { storage?.refresh() }
        }
        .toolbar { toolbar() }
    }

    /// What the toolbar asks for, as a report is kept.
    private var choice: UsageReports.Choice {
        UsageReports.Choice(span: span, agentID: history.agentFilter, grouping: people.isEmpty && grouping == .user ? .agent : grouping,
                            metric: metric, user: people.isEmpty ? nil : user,
                            profiles: Dictionary(profiles.map { ($0.id, $0.displayName) }) { first, _ in first })
    }

    /// The report for the toolbar's choice when one is kept, or else the last one made until the next is ready.
    @ViewBuilder
    private func ledger() -> some View {
        let shown = reports.kept(choice, revision: history.revision) ?? reports.shown
        // Equatable, so the window does not draw the same report again while the next is made.
        UsageLedger(shown: shown, loading: shown == nil && reports.waiting, agents: agentsByID, profileButton: profileButton)
            .equatable()
            .task(id: LedgerQuery(revision: history.revision, choice: choice, visible: visible)) {
                guard visible else { return }
                await reports.show(choice, history: history, people: people)
            }
            .navigationSubtitle(shown.map { rangeText(UsageReport.range($0.choice.span, now: Date()), span: $0.choice.span) } ?? "")
    }

    @ViewBuilder
    private func disk(_ storage: StorageUsage) -> some View {
        let bots = Dictionary(agents.map { ($0.id, $0.displayName) }) { first, _ in first }
        Group {
            if let snapshot = storage.snapshot {
                let report = StorageReport(snapshot: snapshot, grouping: storageGrouping, bots: bots)
                VStack(spacing: 0) {
                    diskSummary(snapshot, storage: storage)
                        .padding([.horizontal, .top], 20)
                    pie(report)
                        .frame(minHeight: 200)
                        .padding(20)
                    Divider()
                    diskBreakdown(report)
                        .frame(minHeight: 140)
                }
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(width: 200)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationSubtitle(cleaningUp ? "Cleaning Up"
            : storage.snapshot.map { "Measured \($0.date.formatted(date: .omitted, time: .shortened))" } ?? "")
    }

    // The same items for every measure: adding and removing them on each switch to or from Disk held the
    // window for a fifth of a second, and the rest came in late. Those that do not apply to Disk are disabled.
    @ToolbarContentBuilder
    private func toolbar() -> some ToolbarContent {
        let filter = Binding(get: { history.agentFilter }, set: { history.agentFilter = $0 })
        let ledger = metric != .disk
        ToolbarItem(placement: .principal) {
            Picker("Period", selection: $span) {
                ForEach(UsageReport.Span.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Period")
            .disabled(!ledger)
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("Bot", selection: filter) {
                Text("All Bots").tag(UUID?.none)
                Divider()
                ForEach(agents) { agent in
                    Label {
                        Text(agent.displayName)
                    } icon: {
                        if let image = BotAvatar.menuImage(for: agent) { Image(nsImage: image) }
                    }
                    .tag(Optional(agent.id))
                }
            }
            .pickerStyle(.menu)
            // Toolbars show only a label's icon unless told otherwise.
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
            .help("Bot")
            .disabled(!ledger)
        }
        if !people.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Picker("User", selection: $user) {
                    Text("All Users").tag(UsageReport.UserFilter?.none)
                    Divider()
                    ForEach(people.users) { Text($0.name).tag(Optional(UsageReport.UserFilter.user($0.id))) }
                    Text(UsagePeople.unknown).tag(Optional(UsageReport.UserFilter.unknown))
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 6)
                .help("User")
                .disabled(!ledger)
            }
        }
        ToolbarSpacer(.fixed)
        // One picker whose choices follow the measure: a picker of its own for Disk would be a new control.
        ToolbarItem(placement: .primaryAction) {
            Picker("Group By", selection: Binding(
                get: { ledger ? grouping.rawValue : storageGrouping.rawValue },
                set: { value in
                    if ledger { grouping = UsageReport.Grouping(rawValue: value) ?? grouping }
                    else { storageGrouping = StorageReport.Grouping(rawValue: value) ?? storageGrouping }
                })) {
                ForEach(ledger ? UsageReport.Grouping.allCases.filter { $0 != .user || !people.isEmpty }.map(\.rawValue)
                               : StorageReport.Grouping.allCases.map(\.rawValue), id: \.self) { Text("By \($0)").tag($0) }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Group By")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            Picker("Measure", selection: $metric) {
                ForEach(UsageReport.Metric.allCases.filter { $0 != .disk || storage != nil }) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Measure")
        }
    }

    /// The period's first and last day, or first and last month.
    private func rangeText(_ range: Range<Date>, span: UsageReport.Span) -> String {
        let last = Calendar.current.date(byAdding: .day, value: -1, to: range.upperBound) ?? range.upperBound
        let style: Date.IntervalFormatStyle = span == .year
            ? .interval.month(.abbreviated).year()
            : .interval.day().month(.abbreviated).year()
        return (range.lowerBound..<last).formatted(style)
    }

    private func diskSummary(_ snapshot: StorageSnapshot, storage: StorageUsage) -> some View {
        HStack(spacing: 0) {
            UsageStyle.stat("Total", StorageReport.summaryText(snapshot.total))
            ForEach([StorageSnapshot.Kind.bots, .conversations, .harnesses, .caches], id: \.self) { kind in
                Divider().frame(height: 36)
                UsageStyle.stat(kind.rawValue, StorageReport.summaryText(snapshot.kinds[kind] ?? 0))
            }
            if let cleanUpSessions {
                Divider().frame(height: 36)
                Button("Clean Up Sessions") {
                    cleaningUp = true
                    Task {
                        await cleanUpSessions()
                        cleaningUp = false
                        storage.refresh()
                    }
                }
                .disabled(cleaningUp)
                .help("Delete bots’ harness sessions unused for a week")
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func pie(_ report: StorageReport) -> some View {
        Chart(report.slices) { slice in
            SectorMark(angle: .value("Size", slice.bytes), angularInset: 1)
                .foregroundStyle(by: .value(storageGrouping.rawValue, slice.group))
                .cornerRadius(3)
        }
        .chartForegroundStyleScale(domain: report.groups, range: report.groups.map { UsageStyle.color(for: $0, in: report.groups) })
        .chartLegend(position: .trailing, alignment: .center)
    }

    private func diskBreakdown(_ report: StorageReport) -> some View {
        let agents = agentsByID
        return Table(report.rows) {
            TableColumn(storageGrouping.rawValue) { row in
                UsageStyle.groupLabel(row.group, color: UsageStyle.color(for: row.group, in: report.groups),
                                      agent: row.agentID.flatMap { agents[$0] }, profileButton: profileButton)
            }
            .width(min: 140, ideal: 260)
            TableColumn("Size") { row in Text(UsageStyle.byteText(row.bytes)) }
                .width(min: 64, ideal: 100)
                .alignment(.numeric)
            TableColumn("Share") { row in
                Text(report.share(of: row)?.formatted(.percent.precision(.fractionLength(0))) ?? "—")
            }
            .width(min: 64, ideal: 88)
            .alignment(.numeric)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .monospacedDigit()
    }
}

/// A report as the Usage window draws it, with the choice it was made for.
private struct UsageLedger: View, Equatable {
    let shown: UsageReports.Shown?
    let loading: Bool
    let agents: [UUID: AgentRecord]
    let profileButton: (@MainActor (AgentRecord) -> AnyView)?
    @State private var selectedBucket: Date?

    nonisolated static func == (lhs: UsageLedger, rhs: UsageLedger) -> Bool {
        lhs.shown == rhs.shown && lhs.loading == rhs.loading && lhs.agents == rhs.agents
    }

    var body: some View {
        Group {
            if let shown, shown.choice.metric == .tasks, shown.report.tasks == 0 {
                ContentUnavailableView("No Tasks", systemImage: "checklist",
                                       description: Text("No tasks were completed in this period."))
            } else if let shown, shown.report.rows.isEmpty {
                ContentUnavailableView("No Usage", systemImage: "chart.bar.xaxis",
                                       description: Text("No tokens were used in this period."))
            } else if let shown {
                VStack(spacing: 0) {
                    summary(shown)
                        .padding([.horizontal, .top], 20)
                    chart(shown)
                        .frame(minHeight: 200)
                        .padding(20)
                    Divider()
                    Group {
                        if shown.choice.metric == .tasks { taskBreakdown(shown) } else { breakdown(shown) }
                    }
                    .frame(minHeight: 140)
                }
            } else {
                Color.clear
            }
        }
        .overlay {
            if loading {
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(width: 200)
            }
        }
    }

    private func summary(_ shown: UsageReports.Shown) -> some View {
        let report = shown.report
        return HStack(spacing: 0) {
            if report.metric == .tasks {
                UsageStyle.stat("Tasks", report.tasks.formatted())
                    .help("Tasks bots marked done.")
                Divider().frame(height: 36)
            }
            UsageStyle.stat("Tokens", UsageStyle.tokenText(report.tokens.total))
            Divider().frame(height: 36)
            UsageStyle.stat("Cost", report.cost.map(UsageStyle.costText) ?? "—")
                .help("Only harnesses that report cost are included.")
            Divider().frame(height: 36)
            if report.metric == .tasks {
                UsageStyle.stat("Tokens per Task", report.tokensPerTask.map(UsageStyle.tokenText) ?? "—")
                    .help(UsageStyle.perTaskHelp)
                Divider().frame(height: 36)
                UsageStyle.stat("Cost per Task", report.costPerTask.map(UsageStyle.costText) ?? "—")
                    .help(UsageStyle.perTaskHelp)
            } else {
                UsageStyle.stat("Cache Hits", report.cacheHitRate.formatted(.percent.precision(.fractionLength(0))))
                    .help("Share of input tokens read from the cache.")
                Divider().frame(height: 36)
                UsageStyle.stat("Input", UsageStyle.tokenText(report.tokens.input + report.tokens.cacheWrite))
                    .help("Input tokens not read from the cache.")
                Divider().frame(height: 36)
                UsageStyle.stat("Output", UsageStyle.tokenText(report.tokens.output))
            }
            Divider().frame(height: 36)
            UsageStyle.stat("Daily Average", text(report.dailyAverage, report.metric))
        }
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func chart(_ shown: UsageReports.Shown) -> some View {
        let (report, choice) = (shown.report, shown.choice)
        let unit = choice.span.bucket
        let selected = selectedBucket.map { Calendar.current.dateInterval(of: unit, for: $0)?.start ?? $0 }
        return Chart {
            ForEach(report.bars) { bar in
                BarMark(x: .value("Date", bar.bucket, unit: unit), y: .value(report.metric.rawValue, bar.value))
                    .foregroundStyle(by: .value(choice.grouping.rawValue, bar.group))
                    .opacity(selected == nil || selected == bar.bucket ? 1 : 0.4)
            }
            if let selected {
                RuleMark(x: .value("Date", selected, unit: unit))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(report.bars.filter { $0.bucket == selected }, date: selected, groups: report.groups, shown: choice)
                    }
            }
        }
        .chartForegroundStyleScale(domain: report.groups, range: report.groups.map { UsageStyle.color(for: $0, in: report.groups) })
        .chartXSelection(value: $selectedBucket)
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(text(number, report.metric)) }
                }
            }
        }
        .chartLegend(position: .top, alignment: .leading)
    }

    private func tooltip(_ bars: [UsageReport.Bar], date: Date, groups: [String], shown choice: UsageReports.Choice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(date, format: choice.span == .year ? .dateTime.month(.wide).year() : .dateTime.weekday().day().month())
                .font(.caption.weight(.semibold))
            ForEach(bars.sorted { $0.value > $1.value }) { bar in
                HStack(spacing: 6) {
                    Circle().fill(UsageStyle.color(for: bar.group, in: groups)).frame(width: 8, height: 8)
                    Text(bar.group)
                    Spacer(minLength: 12)
                    Text(text(bar.value, choice.metric)).monospacedDigit()
                }
                .font(.caption)
            }
        }
        .padding(8)
        .frame(minWidth: 160)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private func breakdown(_ shown: UsageReports.Shown) -> some View {
        let report = shown.report
        return Table(report.rows) {
            TableColumn(shown.choice.grouping.rawValue) { row in
                UsageStyle.groupLabel(row.group, color: UsageStyle.color(for: row.group, in: report.groups),
                                      agent: row.agentID.flatMap { agents[$0] },
                                      showsDepartedAvatar: row.agentID != nil, profileButton: profileButton)
            }
            .width(min: 140, ideal: 200)
            TableColumn("Tokens") { row in Text(UsageStyle.tokenText(row.tokens.total)) }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Input") { row in Text(UsageStyle.tokenText(row.tokens.input + row.tokens.cacheWrite)) }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Output") { row in Text(UsageStyle.tokenText(row.tokens.output)) }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Cached") { row in Text(UsageStyle.tokenText(row.tokens.cacheRead)) }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Cost") { row in Text(row.cost.map(UsageStyle.costText) ?? "—") }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Share") { row in
                Text(report.share(of: row)?.formatted(.percent.precision(.fractionLength(0))) ?? "—")
            }
            .width(min: 64, ideal: 88)
            .alignment(.numeric)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .monospacedDigit()
    }

    /// The tasks measure's own columns: what was completed and what one took on average.
    private func taskBreakdown(_ shown: UsageReports.Shown) -> some View {
        let report = shown.report
        return Table(report.rows) {
            TableColumn(shown.choice.grouping.rawValue) { row in
                UsageStyle.groupLabel(row.group, color: UsageStyle.color(for: row.group, in: report.groups),
                                      agent: row.agentID.flatMap { agents[$0] },
                                      showsDepartedAvatar: row.agentID != nil, profileButton: profileButton)
            }
            .width(min: 140, ideal: 200)
            TableColumn("Tasks") { row in Text(row.tasks.formatted()) }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Tokens") { row in Text(UsageStyle.tokenText(row.tokens.total)) }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Tokens per Task") { row in Text(row.tokensPerTask.map(UsageStyle.tokenText) ?? "—") }
                .width(min: 100, ideal: 110)
                .alignment(.numeric)
            TableColumn("Cost") { row in Text(row.cost.map(UsageStyle.costText) ?? "—") }
                .width(min: 64, ideal: 88)
                .alignment(.numeric)
            TableColumn("Cost per Task") { row in Text(row.costPerTask.map(UsageStyle.costText) ?? "—") }
                .width(min: 90, ideal: 100)
                .alignment(.numeric)
            TableColumn("Share") { row in
                Text(report.share(of: row)?.formatted(.percent.precision(.fractionLength(0))) ?? "—")
            }
            .width(min: 64, ideal: 88)
            .alignment(.numeric)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .monospacedDigit()
    }

    private func text(_ value: Double, _ metric: UsageReport.Metric) -> String {
        switch metric {
        case .cost: UsageStyle.costText(value)
        case .tasks: value.formatted(.number.precision(.fractionLength(0...1)))
        case .tokens, .disk: UsageStyle.tokenText(Int(value))
        }
    }
}

/// What the Usage window's ledger and disk views draw alike.
private enum UsageStyle {
    /// A breakdown row's chart colour, bot avatar and name.
    @MainActor @ViewBuilder
    static func groupLabel(_ group: String, color: Color, agent: AgentRecord?,
                           showsDepartedAvatar: Bool = false, profileButton: (@MainActor (AgentRecord) -> AnyView)?) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            if let agent {
                if let profileButton { profileButton(agent) }
                else { BotAvatar(agent: agent, size: 16, showsShadow: false) }
            } else if showsDepartedAvatar {
                DepartedAuthorAvatar(name: group, size: 16).accessibilityHidden(true)
            }
            Text(group).lineLimit(1)
        }
    }

    /// Categorical hues in fixed order, stepped for the dark surface; anything past them folds into Other.
    static let hues: [Color] = ([0x3987e5, 0xd95926, 0x199e70, 0xc98500, 0xd55181, 0x008300, 0x9085e9] as [Int]).map(color)

    /// Spelled out in steps: as one expression, slower compilers give up type-checking it.
    static func color(_ hex: Int) -> Color {
        let red = Double((hex >> 16) & 0xff) / 255
        let green = Double((hex >> 8) & 0xff) / 255
        let blue = Double(hex & 0xff) / 255
        return Color(red: red, green: green, blue: blue)
    }

    static func color(for group: String, in groups: [String]) -> Color {
        guard group != UsageReport.otherGroup, let index = groups.firstIndex(of: group), index < hues.count else { return .gray }
        return hues[index]
    }

    static func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    static let perTaskHelp = "All usage divided by completed tasks, from the day tasks were first counted."

    static func tokenText(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    static func byteText(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file))
    }

    static func costText(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(value < 1 && value > 0 ? 3 : 2)))
    }
}

private struct LedgerQuery: Equatable {
    let revision: Int
    let choice: UsageReports.Choice
    let visible: Bool
}

/// Reports whether the hosting window is on screen; closing a window only orders it out.
private struct WindowVisibilityObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
    }

    final class ObserverView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.isVisible, options: [.initial, .new]) { [weak self] window, _ in
                // KVO can fire inside SwiftUI layout; defer the state change.
                let visible = window.isVisible
                DispatchQueue.main.async { self?.onChange?(visible) }
            }
            if window == nil { DispatchQueue.main.async { [weak self] in self?.onChange?(false) } }
        }
    }
}
