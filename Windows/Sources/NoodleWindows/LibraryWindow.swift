// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import WinSDK
import WinUI

/// A Library beside the conversation. The space is shared with the sidebar, the search and navigation are not.
@MainActor final class LibraryWindow {
    private let window = Window()
    private let desktop: DesktopSource
    private let hubs: HubSource
    private let frame: Grid
    private let viewer: ScrollViewer
    private let search: TextBox
    private let rows: StackPanel
    private var spaceMenu: SpaceMenu?
    private var detail: LibraryPage?
    private var pages: [LibraryPage] = []
    private var headers: [TextBlock] = []
    private var groups: [Group] = []
    var open: ((String) -> Void)?
    var closed: (() -> Void)?

    enum Group: Equatable {
        case shelf(LibrarySection)
        case results(String)

        var title: String {
            switch self {
            case .shelf(let section): section.title
            case .results(let name): name
            }
        }
    }

    /// Search the listings once, not the shelves where the same private noodlet can appear three times.
    static func groups(in items: [LibraryListing], query: String) -> [(group: Group, items: [LibraryListing])] {
        if let search = ConversationSearch(query) {
            return LibrarySection.found(search, in: items).map { (.results($0.title), $0.items) }
        }
        return LibrarySection.windowsShelves(items).map { (.shelf($0.section), $0.items) }
    }

    init(desktop: DesktopSource, hubs: HubSource) {
        self.desktop = desktop
        self.hubs = hubs
        frame = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid Margin="24,16,24,0" ColumnSpacing="16">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock Text="Library" Style="{StaticResource TitleTextBlockStyle}" VerticalAlignment="Center"/>
            <Button x:Name="SpacePicker" Grid.Column="1" Visibility="Collapsed">
              <StackPanel Orientation="Horizontal" Spacing="10">
                <TextBlock x:Name="SpaceTitle" MaxWidth="180" TextTrimming="CharacterEllipsis"/>
                <FontIcon Glyph="&#xE70D;" FontSize="12"/>
              </StackPanel>
            </Button>
          </Grid>
          <Grid x:Name="Overview" Grid.Row="1" MaxWidth="1440">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
            <TextBox x:Name="Search" Margin="24,16,24,8" PlaceholderText="Search Library" AutomationProperties.Name="Search Library"/>
            <ScrollViewer x:Name="Viewer" Grid.Row="1" HorizontalContentAlignment="Stretch">
              <StackPanel x:Name="Rows" Margin="24,8,24,24" Spacing="12"/>
            </ScrollViewer>
          </Grid>
        </Grid>
        """) as! Grid
        viewer = Xaml.find(frame, "Viewer")
        rows = Xaml.find(frame, "Rows")
        search = Xaml.find(frame, "Search")
        if let edits = desktop.spaceEdits { spaceMenu = SpaceMenu(desktop: desktop, edits: edits, root: frame) }
        window.title = "Library"
        window.systemBackdrop = MicaBackdrop()
        window.content = frame
        try? window.appWindow?.resize(.init(width: 980, height: 720))
        MainWindow.setIcon(of: window)
        window.closed.addHandler { [weak self] _, _ in MainActor.assumeIsolated {
            self?.detail?.hide()
            self?.pages.forEach { $0.hide() }
            self?.closed?()
        } }
        search.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated {
            guard let self else { return }
            _ = try? self.viewer.changeView(nil, 0, nil, true)
            self.refresh(in: self.desktop.shownSpace)
        } }
        viewer.viewChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated {
            guard let self else { return }
            self.pages.forEach { $0.extendResults(in: self.viewer) }
        } }
        frame.previewKeyDown.addHandler { [weak self] _, args in MainActor.assumeIsolated {
            guard let self, let args, !Shortcuts.isRecording else { return }
            let key = Shortcuts.pressed(args.key.rawValue)
            if Shortcuts.shortcut(for: key) == .searchConversations {
                self.back()
                _ = try? self.search.focus(.keyboard)
                try? self.search.selectAll()
            } else if key == Shortcuts.fullScreen {
                MainWindow.toggleFullScreen(self.window)
            } else if key.code == 0x1B, self.detail != nil {
                self.back()
            } else if key.control, !key.alt, !key.shift, (0x31...0x39).contains(key.code) {
                let choices = self.desktop.shownSpace.spaces.choices
                let index = Int(key.code - 0x31)
                guard choices.count > 1, choices.indices.contains(index) else { return }
                self.desktop.choose(choices[index].choice)
            } else { return }
            args.handled = true
        } }
    }

    func activate() {
        refresh(in: desktop.shownSpace)
        try? window.activate()
        if let handle = MainWindow.handle(of: window) {
            if IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
            SetForegroundWindow(handle)
        }
    }

    func close() { try? window.close() }

    private func show(_ section: LibrarySection) {
        let page = LibraryPage(section: section, desktop: desktop, hubs: hubs)
        page.back = { [weak self] in self?.back() }
        page.open = open
        let button: Button = Xaml.find(page.root, "Back")
        try? AutomationProperties.setName(button, "Back to Library")
        try? ToolTipService.setToolTip(button, "Back to Library")
        detail = page
        (Xaml.find(frame, "Overview") as Grid).visibility = .collapsed
        try? Grid.setRow(page.root, 1)
        frame.children.append(page.root)
        page.refresh(in: desktop.shownSpace)
        _ = try? button.focus(.keyboard)
    }

    private func back() {
        guard let detail else { return }
        detail.hide()
        frame.children.removeAt(frame.children.size - 1)
        self.detail = nil
        (Xaml.find(frame, "Overview") as Grid).visibility = .visible
        refresh(in: desktop.shownSpace)
        if let index = groups.firstIndex(of: .shelf(detail.section)) { pages[index].focus(column: 0, lastRow: false) }
    }

    func refresh(in space: DesktopSpace) {
        spaceMenu?.refresh(space.spaces, alwaysShow: true)
        if let detail { detail.refresh(in: space); return }
        let shelves = Self.groups(in: space.library, query: search.text)
        let next = shelves.map(\.group)
        var restore: (Int, Int)?
        if next != groups || next.isEmpty {
            if !next.isEmpty, let row = pages.firstIndex(where: { $0.focusedColumn != nil }), let column = pages[row].focusedColumn {
                restore = (next.firstIndex(of: groups[row]) ?? min(row, next.count - 1), column)
            }
            pages.forEach { $0.hide() }
            pages.removeAll()
            headers.removeAll()
            rows.children.clear()
            groups = next
            if next.isEmpty {
                rows.children.append(MessageText.plain(ConversationSearch(search.text) == nil
                    ? "No noodlets, computers or browsers in this space." : "No matches."))
            }
            for (group, items) in shelves { append(group, kind: items[0].kind) }
        }
        for (index, shelf) in shelves.enumerated() {
            headers[index].text = "\(shelf.group.title)  \(shelf.items.count)"
            pages[index].refresh(in: space, group: shelf.items)
        }
        if let (row, column) = restore { pages[row].focus(column: column, lastRow: false) }
    }

    private func append(_ group: Group, kind: LibraryListing.Kind) {
        let header: TextBlock
        let page: LibraryPage
        switch group {
        case .shelf(let section):
            let title = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource SubtleButtonStyle}">
              <StackPanel Orientation="Horizontal" Spacing="8">
                <FontIcon Glyph="\(section.glyph)" FontSize="16"/>
                <TextBlock x:Name="Label" Style="{StaticResource SubtitleTextBlockStyle}"/>
                <FontIcon Glyph="&#xE76C;" FontSize="12"/>
              </StackPanel>
            </Button>
            """) as! Button
            header = Xaml.find(title, "Label")
            try? AutomationProperties.setName(title, "Show all " + section.title)
            title.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.show(section) } }
            rows.children.append(title)
            page = LibraryPage(section: section, desktop: desktop, hubs: hubs, layout: .shelf)
        case .results:
            header = TextBlock()
            header.fontSize = 18
            rows.children.append(header)
            let section: LibrarySection = kind == .computer ? .computers : kind == .browser ? .browsers : .recent
            page = LibraryPage(section: section, desktop: desktop, hubs: hubs, layout: .results)
        }
        headers.append(header)
        let index = pages.count
        page.open = open
        page.move = { [weak self] down, column in
            let next = index + (down ? 1 : -1)
            guard let self, self.pages.indices.contains(next) else { return }
            self.pages[next].focus(column: column, lastRow: !down)
        }
        page.revealInWindow = { [weak self] button in
            if let self { LibraryPage.reveal(button, in: self.viewer) }
        }
        pages.append(page)
        rows.children.append(page.root)
    }
}
