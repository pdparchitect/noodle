// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import NoodleRuntime
import Observation
import WinUI

/// What this PC's bots used, from the shared UsageReport over the ledger this PC keeps, as the Mac's Usage window shows
/// it: by bot, period and grouping, in tokens or cost, with its totals, a chart by day or month, and a table.
@MainActor final class LocalUsageView {
    let root: StackPanel
    private let runtime: LocalRuntime
    private let bot = ComboBox(), period = ComboBox(), grouping = ComboBox(), measure = ComboBox()
    private let content: StackPanel
    private var bots: [Foundation.UUID?] = [nil]
    private var filling = false
    private var loading: Task<Void, Never>?
    private static let groupings: [UsageReport.Grouping] = [.agent, .harness, .profile, .model]
    private static let measures: [UsageReport.Metric] = [.tokens, .cost, .tasks]

    init(runtime: LocalRuntime) {
        self.runtime = runtime
        root = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="16">
          <StackPanel x:Name="Controls" Orientation="Horizontal" Spacing="8"/>
          <StackPanel x:Name="Content" Spacing="16"/>
        </StackPanel>
        """) as! StackPanel
        content = Xaml.find(root, "Content")
        let controls: StackPanel = Xaml.find(root, "Controls")
        for (box, name, titles, chosen) in [(bot, "Bot", [], 0), (period, "Period", UsageReport.Span.allCases.map(\.rawValue), 1),
                                            (grouping, "Group By", Self.groupings.map { "By \($0.rawValue)" }, 0),
                                            (measure, "Measure", Self.measures.map(\.rawValue), 0)] as [(ComboBox, String, [String], Int32)] {
            try? AutomationProperties.setName(box, name)
            for title in titles { box.items.append(title) }
            if !titles.isEmpty { box.selectedIndex = chosen }
            box.selectionChanged.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated { if self?.filling == false { self?.load() } }
            }
            controls.children.append(box)
        }
    }

    /// Shows one bot's usage, or every bot's with nil.
    func show(bot chosen: Foundation.UUID?) {
        filling = true
        let agents = (try? runtime.repository.loadAgents()) ?? []
        bots = [nil] + agents.map(\.id)
        bot.items.clear()
        bot.items.append("All Bots")
        for agent in agents { bot.items.append(agent.displayName) }
        bot.selectedIndex = Int32(bots.firstIndex(of: chosen) ?? 0)
        filling = false
        load()
    }

    /// Stops following the bots' turns, as another page shows.
    func hide() {
        loading?.cancel()
        loading = nil
    }

    private func load() {
        guard bot.selectedIndex >= 0, period.selectedIndex >= 0, grouping.selectedIndex >= 0, measure.selectedIndex >= 0 else { return }
        let agent = bots[Int(bot.selectedIndex)], span = UsageReport.Span.allCases[Int(period.selectedIndex)]
        let group = Self.groupings[Int(grouping.selectedIndex)], metric = Self.measures[Int(measure.selectedIndex)]
        let profiles = Dictionary(((try? runtime.repository.harnessProfiles.load()) ?? []).map { ($0.id, $0.displayName) }) { first, _ in first }
        loading?.cancel()
        loading = Task { @MainActor [weak self, usage = runtime.usage] in
            while !Task.isCancelled {
                let now = Date(), range = UsageReport.range(span, now: now)
                let days = await usage.loadDays(from: range.lowerBound, to: range.upperBound, agentID: agent)
                let report = await Task.detached(priority: .userInitiated) {
                    UsageReport(days: days, span: span, grouping: group, metric: metric, now: now, profiles: profiles)
                }.value
                guard !Task.isCancelled else { return }
                self?.draw(report, range: range, span: span, grouping: group)
                // Again once a bot uses more, at most every few seconds.
                let revision = usage.revision
                repeat { try? await Task.sleep(for: .seconds(3)) } while !Task.isCancelled && usage.revision == revision
            }
        }
    }

    // MARK: Drawing

    private func draw(_ report: UsageReport, range: Range<Date>, span: UsageReport.Span, grouping: UsageReport.Grouping) {
        content.children.clear()
        guard !report.rows.isEmpty, report.metric != .tasks || report.tasks > 0 else {
            content.children.append(Xaml.load("""
            <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Text="\(report.metric == .tasks ? "No tasks were completed in this period." : "No tokens were used in this period.")"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            """) as! TextBlock)
            return
        }
        content.children.append(Xaml.load(Self.summary(report)) as! UIElement)
        content.children.append(Xaml.load(Self.chart(report, buckets: Self.buckets(range, by: span.bucket), span: span)) as! UIElement)
        content.children.append(Xaml.load(Self.table(report, grouping: grouping)) as! UIElement)
    }

    /// The first day of each day or month of the period, whether anything was used in it or not.
    static func buckets(_ range: Range<Date>, by unit: Calendar.Component, calendar: Calendar = .current) -> [Date] {
        var dates: [Date] = [], date = range.lowerBound
        while date < range.upperBound, dates.count < 400 {
            dates.append(date)
            guard let next = calendar.date(byAdding: unit, value: 1, to: date) else { break }
            date = next
        }
        return dates
    }

    /// The Mac's hues, which read apart on a light and a dark window alike, in the report's order; grey for Other.
    private static let hues = ["#3987E5", "#D95926", "#199E70", "#C98500", "#D55181", "#008300", "#9085E9"]
    private static func hue(_ group: String, in groups: [String]) -> String {
        guard group != UsageReport.otherGroup, let index = groups.firstIndex(of: group), hues.indices.contains(index) else { return "#8A8A8A" }
        return hues[index]
    }

    private static func text(_ value: Double, _ metric: UsageReport.Metric) -> String {
        switch metric {
        case .cost: LinkUsageSummary.shown(cost: value)
        case .tasks: value.formatted(.number.precision(.fractionLength(0...1)))
        case .tokens, .disk: LinkUsageSummary.shown(tokens: Int(value))
        }
    }

    private static func summary(_ report: UsageReport) -> String {
        let figures = report.metric == .tasks ? [
            ("Tasks", "\(report.tasks)"), ("Tokens", LinkUsageSummary.shown(tokens: report.tokens.total)),
            ("Cost", report.cost.map(LinkUsageSummary.shown(cost:)) ?? "—"),
            ("Tokens per task", report.tokensPerTask.map(LinkUsageSummary.shown(tokens:)) ?? "—"),
            ("Cost per task", report.costPerTask.map(LinkUsageSummary.shown(cost:)) ?? "—"),
            ("Daily average", text(report.dailyAverage, report.metric))] : [("Tokens", LinkUsageSummary.shown(tokens: report.tokens.total)), ("Cost", report.cost.map(LinkUsageSummary.shown(cost:)) ?? "—"),
                       ("Cache hits", "\(Int((report.cacheHitRate * 100).rounded()))%"),
                       ("Input", LinkUsageSummary.shown(tokens: report.tokens.input + report.tokens.cacheWrite)),
                       ("Output", LinkUsageSummary.shown(tokens: report.tokens.output)), ("Daily average", text(report.dailyAverage, report.metric))]
        let cells = figures.enumerated().map { index, figure in
            """
            <StackPanel Grid.Column="\(index)" Spacing="2">
              <TextBlock Text="\(figure.0)" Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              <TextBlock Text="\(figure.1)" Style="{StaticResource SubtitleTextBlockStyle}"/>
            </StackPanel>
            """
        }.joined()
        return """
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="16,12" CornerRadius="8" BorderThickness="1" ColumnSpacing="12"
              Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}">
          <Grid.ColumnDefinitions>\(String(repeating: "<ColumnDefinition/>", count: figures.count))</Grid.ColumnDefinitions>\(cells)
        </Grid>
        """
    }

    /// The least of 1, 2 or 5 times a power of ten that is no less than `value`, for the top of the chart.
    static func ceiling(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        let power = pow(10, floor(log10(value)))
        return ([1, 2, 5, 10].map { $0 * power }.first { $0 >= value * 0.999999 }) ?? value
    }

    /// Stacked columns, one for each day or month, whose tooltip says what each part is; the table below says the same in words.
    private static func chart(_ report: UsageReport, buckets: [Date], span: UsageReport.Span) -> String {
        let height = 200.0, bars = Dictionary(grouping: report.bars, by: \.bucket)
        let top = ceiling(bars.values.map { $0.reduce(0) { $0 + $1.value } }.max() ?? 0)
        let columns = buckets.enumerated().map { index, date -> String in
            let parts = (bars[date] ?? []).filter { $0.value > 0 }
            let name = span == .year ? date.formatted(.dateTime.month(.wide).year()) : date.formatted(.dateTime.weekday().day().month())
            let words = ([name] + (parts.isEmpty ? ["Nothing used"] : parts.sorted { $0.value > $1.value }.map { "\($0.group): \(text($0.value, report.metric))" }))
            let shown = words.map(MessageText.escaped).joined(separator: "&#10;")
            // The first group at the bottom; a sliver of the page between the parts.
            let stack = parts.reversed().enumerated().map { place, bar in
                let size = max(1, bar.value / top * height - (place > 0 ? 2 : 0))
                return #"<Rectangle Height="\#(size)" Margin="0,\#(place > 0 ? 2 : 0),0,0" Fill="\#(hue(bar.group, in: report.groups))""#
                    + (place == 0 ? #" RadiusX="2" RadiusY="2""# : "") + "/>"
            }.joined()
            return """
            <Grid Grid.Column="\(index + 1)" Background="Transparent" ToolTipService.ToolTip="\(shown)" AutomationProperties.Name="\(words.map(MessageText.escaped).joined(separator: ", "))">
              <StackPanel VerticalAlignment="Bottom" MaxWidth="28" Margin="2,0">\(stack)</StackPanel>
            </Grid>
            """
        }.joined()
        let lines = [1.0, 0.5, 0].map { part in
            """
            <Border Grid.Column="1" Grid.ColumnSpan="\(buckets.count)" BorderThickness="0,1,0,0" BorderBrush="{ThemeResource DividerStrokeColorDefaultBrush}"
                    VerticalAlignment="Top" Height="1" Margin="0,\(height * (1 - part)),0,0"/>
            <TextBlock Text="\(part == 0 ? "0" : text(top * part, report.metric))" Style="{StaticResource CaptionTextBlockStyle}" HorizontalAlignment="Right"
                       VerticalAlignment="Top" Margin="0,\(min(height - 16, max(0, height * (1 - part) - 8))),8,0" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            """
        }.joined()
        // A date under every few columns, so the names never meet.
        let every = max(1, Int((Double(buckets.count) / 7).rounded(.up)))
        let dates = buckets.enumerated().filter { $0.offset.isMultiple(of: every) }.map { index, date in
            let words = span == .year ? date.formatted(.dateTime.month(.abbreviated)) : date.formatted(.dateTime.day().month(.abbreviated))
            return """
            <TextBlock Grid.Row="1" Grid.Column="\(index + 1)" Grid.ColumnSpan="\(min(every, buckets.count - index))" Margin="2,6,0,0" Text="\(MessageText.escaped(words))"
                       Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            """
        }.joined()
        let legend = report.groups.count < 2 ? "" : report.groups.map { group in
            """
            <StackPanel Orientation="Horizontal" Spacing="6"><Ellipse Width="8" Height="8" Fill="\(hue(group, in: report.groups))"/>\
            <TextBlock Text="\(MessageText.escaped(group))" Style="{StaticResource CaptionTextBlockStyle}"/></StackPanel>
            """
        }.joined()
        return """
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Spacing="12">
          <StackPanel Orientation="Horizontal" Spacing="16">\(legend)</StackPanel>
          <Grid>
            <Grid.RowDefinitions><RowDefinition Height="\(Int(height) + 1)"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <Grid.ColumnDefinitions><ColumnDefinition Width="56"/>\(String(repeating: "<ColumnDefinition/>", count: buckets.count))</Grid.ColumnDefinitions>
            \(lines)\(columns)\(dates)
          </Grid>
        </StackPanel>
        """
    }

    private static func table(_ report: UsageReport, grouping: UsageReport.Grouping) -> String {
        let titles = [grouping.rawValue] + (report.metric == .tasks ? ["Tasks", "Tokens", "Tokens per Task", "Cost", "Cost per Task", "Share"]
                                                                    : ["Tokens", "Input", "Output", "Cached", "Cost", "Share"])
        func cell(_ words: String, _ column: Int, style: String = "BodyTextBlockStyle", secondary: Bool = false) -> String {
            """
            <TextBlock Grid.Column="\(column)" Text="\(MessageText.escaped(words))" Style="{StaticResource \(style)}" HorizontalAlignment="\(column == 0 ? "Left" : "Right")"
                       TextTrimming="CharacterEllipsis"\(secondary ? #" Foreground="{ThemeResource TextFillColorSecondaryBrush}""# : "")/>
            """
        }
        let columns = "<Grid.ColumnDefinitions><ColumnDefinition Width=\"2.4*\"/>" + String(repeating: "<ColumnDefinition/>", count: 6) + "</Grid.ColumnDefinitions>"
        let head = titles.enumerated().map { cell($1, $0, style: "CaptionTextBlockStyle", secondary: true) }.joined()
        let rows = report.rows.map { row -> String in
            let share = report.share(of: row).map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
            let values = report.metric == .tasks ? [
                "\(row.tasks)", LinkUsageSummary.shown(tokens: row.tokens.total), row.tokensPerTask.map(LinkUsageSummary.shown(tokens:)) ?? "—",
                row.cost.map(LinkUsageSummary.shown(cost:)) ?? "—", row.costPerTask.map(LinkUsageSummary.shown(cost:)) ?? "—", share] : [
                          LinkUsageSummary.shown(tokens: row.tokens.total), LinkUsageSummary.shown(tokens: row.tokens.input + row.tokens.cacheWrite),
                          LinkUsageSummary.shown(tokens: row.tokens.output), LinkUsageSummary.shown(tokens: row.tokens.cacheRead),
                          row.cost.map(LinkUsageSummary.shown(cost:)) ?? "—", share]
            return """
            <Grid Padding="12,8" BorderThickness="0,1,0,0" BorderBrush="{ThemeResource DividerStrokeColorDefaultBrush}">\(columns)
              <StackPanel Orientation="Horizontal" Spacing="8"><Ellipse Width="8" Height="8" Fill="\(hue(row.group, in: report.groups))"/>\(cell(row.group, 0))</StackPanel>
              \(values.enumerated().map { cell($1, $0 + 1) }.joined())
            </Grid>
            """
        }.joined()
        return """
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" CornerRadius="8" BorderThickness="1"
                    Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}">
          <Grid Padding="12,8">\(columns)\(head)</Grid>\(rows)
        </StackPanel>
        """
    }
}
