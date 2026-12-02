import Foundation
import HubClient
import HubLink
import WindowsFoundation
import WinUI

/// Usage, in the window beside the sidebar: tokens and cost on a Hub over a period, by bot, harness or model, or for
/// an admin by person, with the plan limits that hold, as `noodlectl usage` shows them.
@MainActor final class UsagePage {
    let root: ScrollViewer
    private let hubs: HubSource
    private let hub: ComboBox, period: ComboBox, grouping: ComboBox
    private let summary: TextBlock, rows: StackPanel, limits: StackPanel
    private var loading: Task<Void, Never>?

    private static let periods: [(String, TimeInterval)] = [("Today", 0), ("Last 7 Days", 7), ("Last 30 Days", 30)]

    init(hubs: HubSource) {
        self.hubs = hubs
        root = Xaml.load("""
        <ScrollViewer xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <StackPanel Padding="24,16,24,24" Spacing="12" MaxWidth="720" HorizontalAlignment="Left">
            <TextBlock Text="Usage" Style="{StaticResource TitleTextBlockStyle}"/>
            <StackPanel Orientation="Horizontal" Spacing="8">
              <ComboBox x:Name="Hub" MinWidth="160"/>
              <ComboBox x:Name="Period" MinWidth="140"/>
              <ComboBox x:Name="Grouping" MinWidth="140"/>
            </StackPanel>
            <TextBlock x:Name="Summary" TextWrapping="Wrap" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            <StackPanel x:Name="Rows" Spacing="4"/>
            <StackPanel x:Name="Limits" Spacing="4"/>
          </StackPanel>
        </ScrollViewer>
        """) as! ScrollViewer
        hub = Xaml.find(root, "Hub")
        period = Xaml.find(root, "Period")
        grouping = Xaml.find(root, "Grouping")
        summary = Xaml.find(root, "Summary")
        rows = Xaml.find(root, "Rows")
        limits = Xaml.find(root, "Limits")
        for (name, _) in Self.periods { period.items.append(name) }
        period.selectedIndex = 1
        for box in [hub, period, grouping] {
            box.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.load() } }
        }
    }

    private var chats: HubChats? {
        let joined = hubs.hubs.chats
        return joined.indices.contains(Int(hub.selectedIndex)) ? joined[Int(hub.selectedIndex)] : joined.first
    }

    /// The groupings offered: by person only to an admin, who sees everyone's.
    private var groupings: [LinkUsageQuery.Grouping] {
        chats?.pairing.status?.isAdmin == true ? [.bot, .person, .harness, .model] : [.bot, .harness, .model]
    }

    func show() {
        loading?.cancel()
        hub.items.clear()
        for chats in hubs.hubs.chats { hub.items.append(chats.hubName) }
        hub.selectedIndex = 0
        hub.visibility = hubs.hubs.chats.count > 1 ? .visible : .collapsed
        grouping.items.clear()
        for choice in groupings { grouping.items.append("By \(choice.rawValue.capitalized)") }
        grouping.selectedIndex = 0
        load()
    }

    private func load() {
        guard let chats, grouping.selectedIndex >= 0, period.selectedIndex >= 0 else { return }
        let days = Self.periods[Int(period.selectedIndex)].1
        let to = Date(), start = Calendar.current.startOfDay(for: to)
        let from = days == 0 ? start : start.addingTimeInterval(-(days - 1) * 86_400)
        let by = groupings[min(Int(grouping.selectedIndex), groupings.count - 1)]
        loading?.cancel()
        summary.text = "Loading…"
        loading = Task { @MainActor in
            do {
                let usage = try await chats.usage(from: from, to: to, by: by)
                guard !Task.isCancelled else { return }
                show(usage)
            } catch {
                guard !Task.isCancelled else { return }
                summary.text = error.localizedDescription
                rows.children.clear()
                limits.children.clear()
            }
        }
    }

    private func show(_ usage: LinkUsageSummary) {
        summary.text = "\(Self.tokens(usage.tokens.total)) tokens" + (usage.cost.map { " · \(Self.cost($0))" } ?? "")
        rows.children.clear()
        if usage.rows.isEmpty { rows.children.append(Self.text("Nothing used in this period.", secondary: true)) }
        for row in usage.rows {
            let parts = [row.name, "\(Self.tokens(row.tokens.total)) tokens", row.cost.map(Self.cost),
                         row.share.map { String(format: "%.0f%%", $0 * 100) }]
            rows.children.append(Self.text(parts.compactMap { $0 }.joined(separator: " · ")))
        }
        limits.children.clear()
        for limit in usage.limits {
            let held = limit.heldUntil.map { ", held until \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            limits.children.append(Self.text(
                "\(limit.person) on \(limit.plan): \(Self.tokens(limit.used)) of \(Self.tokens(limit.limit)) tokens per \(limit.period)\(held)",
                secondary: true))
        }
    }

    private static func tokens(_ count: Int) -> String { LinkUsageSummary.shown(tokens: count) }

    private static func cost(_ dollars: Double) -> String { LinkUsageSummary.shown(cost: dollars) }

    private static func text(_ words: String, secondary: Bool = false) -> TextBlock {
        let block = Xaml.load("""
        <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TextWrapping="Wrap" IsTextSelectionEnabled="True"\(
            secondary ? #" Foreground="{ThemeResource TextFillColorSecondaryBrush}""# : "")/>
        """) as! TextBlock
        block.text = words
        return block
    }
}
