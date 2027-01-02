// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleRuntime
import WinSDK
import WinUI

/// What a bot has been doing, as the Mac's Show Activity window shows it: its log, newest at the bottom, kept to the end
/// while the end shows. One per bot, by its sidebar ID.
@MainActor final class ActivityWindow {
    /// A bot's log. One on a Hub is filled by `follow` while the window is open.
    struct Source {
        let log: ActivityLog
        var follow: (@MainActor (ActivityLog) async -> Void)?
    }

    private static var opened: [String: ActivityWindow] = [:]

    static func show(_ id: String, name: String, source: Source) {
        let shown = opened[id] ?? ActivityWindow(source)
        if opened[id] == nil {
            opened[id] = shown
            shown.window.closed.addHandler { _, _ in
                MainActor.assumeIsolated { opened.removeValue(forKey: id)?.stop() }
            }
        }
        shown.window.title = "\(name) — Activity"
        try? shown.window.activate()
        if let handle = MainWindow.handle(of: shown.window), IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
    }

    /// Titles each with its bot's name as it is now; closes one whose bot is gone or has no activity to show any more.
    static func update(_ name: (String) -> String?) {
        for (id, shown) in opened {
            if let name = name(id) { shown.window.title = "\(name) — Activity" } else { try? shown.window.close() }
        }
    }

    /// A line on screen, as it was at `revision`.
    private struct Row {
        let id: Foundation.UUID
        var revision: Int
        let title: TextBlock
        let detail: TextBlock
    }

    private let window = Window()
    private let log: ActivityLog
    private let scroll: ScrollViewer, lines: StackPanel, empty: TextBlock, heading: TextBlock
    private let copy: Button, clear: Button
    private var rows: [Row] = []
    private var revision = -1
    private var tasks: [Task<Void, Never>] = []

    private init(_ source: Source) {
        log = source.log
        let root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid Padding="24,12" ColumnSpacing="8">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock x:Name="Heading" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            <Button x:Name="Copy" Grid.Column="1" Content="Copy All"/>
            <Button x:Name="Clear" Grid.Column="2" Content="Clear"/>
          </Grid>
          <ScrollViewer x:Name="Scroll" Grid.Row="1" HorizontalScrollMode="Disabled" HorizontalContentAlignment="Stretch">
            <StackPanel x:Name="Lines" Margin="24,4,24,24" Spacing="12"/>
          </ScrollViewer>
          <TextBlock x:Name="Empty" Grid.Row="1" Text="No activity yet" HorizontalAlignment="Center" VerticalAlignment="Center"
                     Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        </Grid>
        """) as! Grid
        scroll = Xaml.find(root, "Scroll")
        lines = Xaml.find(root, "Lines")
        empty = Xaml.find(root, "Empty")
        heading = Xaml.find(root, "Heading")
        copy = Xaml.find(root, "Copy")
        clear = Xaml.find(root, "Clear")
        window.systemBackdrop = MicaBackdrop()
        window.content = root
        try? window.appWindow?.resize(.init(width: 760, height: 560))
        MainWindow.setIcon(of: window)
        copy.click.addHandler { [log] _, _ in MainActor.assumeIsolated { Clipboard.copy(log.text) } }
        // A Hub keeps its own log: this empties the window only.
        clear.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated {
            self?.log.clear()
            self?.refresh()
        } }
        // The latest shows first, once the lines can be measured.
        root.loaded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.scrollToEnd() } }
        refresh()
        // A few times a second, however fast a bot writes.
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.refresh()
            }
        })
        if let follow = source.follow { tasks.append(Task { [log] in await follow(log) }) }
    }

    private func stop() { tasks.forEach { $0.cancel() } }

    private func refresh() {
        guard revision != log.revision else { return }
        revision = log.revision
        heading.text = log.activityTitle ?? ""
        let entries = log.entries
        let atEnd = scroll.verticalOffset >= scroll.scrollableHeight - 48
        // The log adds at its end and drops from its start.
        while let first = rows.first, first.id != entries.first?.id {
            rows.removeFirst()
            lines.children.removeAt(0)
        }
        for (index, entry) in entries.enumerated() {
            if index == rows.count { append(entry) }
            else if rows[index].revision != entry.revision { set(entry, at: index) }
        }
        empty.visibility = entries.isEmpty ? .visible : .collapsed
        copy.isEnabled = !entries.isEmpty
        clear.isEnabled = !entries.isEmpty
        if atEnd { scrollToEnd() }
    }

    private func append(_ entry: ActivityEntry) {
        let row = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
              ColumnSpacing="12" RowSpacing="2">
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <TextBlock x:Name="Title" TextWrapping="Wrap" IsTextSelectionEnabled="True" Style="{StaticResource BodyStrongTextBlockStyle}"/>
          <TextBlock x:Name="Time" Grid.Column="1" Style="{StaticResource CaptionTextBlockStyle}"
                     Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          <TextBlock x:Name="Detail" Grid.Row="1" Grid.ColumnSpan="2" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Consolas"
                     FontSize="12" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        </Grid>
        """) as! Grid
        (Xaml.find(row, "Time") as TextBlock).text = entry.date.formatted(.dateTime.hour().minute().second())
        rows.append(Row(id: entry.id, revision: entry.revision, title: Xaml.find(row, "Title"), detail: Xaml.find(row, "Detail")))
        set(entry, at: rows.count - 1)
        lines.children.append(row)
    }

    private func set(_ entry: ActivityEntry, at index: Int) {
        let detail = entry.detail.trimmingCharacters(in: .newlines), row = rows[index]
        rows[index].revision = entry.revision
        // Setting the words again would drop what the person selected in them.
        if row.title.text != entry.title { row.title.text = entry.title }
        if row.detail.text != detail { row.detail.text = detail }
        row.detail.visibility = detail.isEmpty ? .collapsed : .visible
    }

    private func scrollToEnd() {
        try? scroll.updateLayout()
        _ = try? scroll.changeView(nil, scroll.scrollableHeight, nil, true)
    }
}
