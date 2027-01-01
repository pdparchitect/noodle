// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleCore
import NoodletFormat
import WinUI

extension HubChats {
    func offers(_ item: LinkItem) -> Bool {
        let status = pairing.status
        switch item {
        case .computer: return offersComputers
        case .browser: return status?.hasLibrary == true && status?.offersBrowsers == true
        case .noodlet: return status?.hasLibrary == true && status?.offersNoodlets == true && status?.streamsNoodlets == true
        }
    }
}

/// Only the computers the Hub lists for the signed-in person can supply a screen, including when off.
/// A Hub can be joined again as another person in the same pairing directory.
@MainActor final class LibraryScreens {
    private let root: URL
    private let write: (Data, URL) throws -> Void
    private var folder: URL?
    private(set) var user: UUID?
    private var computers: Set<UUID>?
    private(set) var revision = 0

    init(directory: URL, write: @escaping (Data, URL) throws -> Void = AtomicFile.write) {
        self.write = write
        root = directory.appendingPathComponent("Computer Screens", isDirectory: true)
    }

    func update(status: LinkStatus?, computers listed: [LinkComputer]?) {
        let user = status.flatMap { $0.offersComputers && $0.hasLibrary ? $0.userID : nil }
        let next = user.map { root.appendingPathComponent($0.uuidString, isDirectory: true) }
        let ids = listed.map { Set($0.filter { $0.hasDesktop != false }.map(\.id)) }
        guard next != folder || ids != computers else { return }
        revision += 1
        let files = FileManager.default
        // On reopening, wait for the person's first listing (which can itself be empty)
        // before pruning their folder. There can also be a previous person's folder.
        if next != folder || revision == 1 {
            for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] where name != user?.uuidString {
                try? files.removeItem(at: root.appendingPathComponent(name))
            }
        }
        if let next, let ids {
            for name in (try? files.contentsOfDirectory(atPath: next.path)) ?? [] {
                let file = next.appendingPathComponent(name)
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !ids.contains(id) {
                    try? files.removeItem(at: file)
                }
            }
        }
        self.user = user
        folder = next
        computers = ids
    }

    func file(_ id: UUID) -> URL? { folder.map { ComputerScreens.file(id, in: $0) } }

    func load(_ id: UUID, current: () -> Bool, request: (LinkRequest) async throws -> LinkResponse,
              show: (Data?) -> Void) async {
        guard let file = file(id), let folder, computers?.contains(id) == true else { return }
        let revision = revision
        await ComputerScreens.load(id, in: folder, allowed: { self.revision == revision && current() },
                                   request: request, write: write) { data in
            if data == nil { try? FileManager.default.removeItem(at: file) }
            show(data)
        }
    }
}

/// Keep the last snapshot for offline browsing. Reload after reconnecting or a change event.
/// Serialize requests so a slow old response cannot replace a newer list.
@MainActor final class JoinedLibrary {
    let chats: HubChats
    let cache: HubLibrary
    let screens: LibraryScreens
    private var revision: Int?
    private var loading = false
    private var requested = false

    init(_ chats: HubChats) {
        self.chats = chats
        cache = HubLibrary(pairing: chats.pairing)
        screens = LibraryScreens(directory: chats.pairing.directory)
        cache.onShareRevoked = { [weak pairing = chats.pairing] id in
            NoodletPlayer.reconcile { $0 !== pairing || $1 != id }
        }
    }

    func followChanges(force: Bool = false) {
        let status = chats.pairing.status
        screens.update(status: status, computers: chats.computerListUserID == status?.userID ? chats.computers : nil)
        let next = chats.noodletRevision
        guard chats.isConnected, chats.pairing.status?.hasLibrary == true, chats.pairing.status?.offersNoodlets == true
        else { revision = nil; requested = false; return }
        guard force || revision != next else { return }
        revision = next
        requested = true
        guard !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            while requested {
                requested = false
                do { try await cache.refresh() } catch { revision = nil }
            }
        }
    }

    func screen(_ id: UUID, show: (Data?) -> Void) async {
        let pairing = chats.pairing
        guard let user = screens.user, let hub = chats.spaceKey else { return }
        await screens.load(id, current: {
            self.chats.spaceKey == hub && pairing.status?.userID == user && pairing.status?.hasLibrary == true
                && self.chats.computerListUserID == user && self.chats.offersComputers
                && self.chats.computers.contains { $0.id == id && $0.hasDesktop != false }
        }, request: pairing.request, show: show)
    }

    func listings(computers: [LinkComputer]) -> [LibraryListing] {
        let kept = Dictionary(cache.noodlets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return cache.listings(computers: computers, browsers: chats.browsers, bots: { $0 }).compactMap { item in
            guard item.kind == .noodlet else { return chats.offers(item.linkItem) ? item : nil }
            guard let noodlet = kept[item.id], actions(for: item, kept: noodlet) != nil else { return nil }
            return item
        }
    }

    /// Sharing a copy does not grant a live session on the source Hub.
    struct Actions: Equatable {
        enum Sharing: String {
            case share = "Share with People…"
            case manage = "Manage sharing"
            case details = "Details"
        }
        enum Opening { case stream, sharedCopy }
        let opening: Opening?
        var canOpen: Bool { opening != nil }
        let sharing: Sharing?
        let credit: String?
        var primary: String { canOpen ? "Open" : sharing?.rawValue ?? "Details" }
    }

    func actions(for listing: LibraryListing, kept: LinkKeptNoodlet) -> Actions? {
        guard let status = chats.pairing.status, status.hasLibrary, status.offersNoodlets else { return nil }
        if let share = kept.share {
            let playable = !listing.isPrivate && kept.streamOnly != true && status.userID != nil && cache.disabled != true
            return Actions(opening: playable ? .sharedCopy : nil, sharing: share.isOwner ? .manage : .details,
                           credit: listing.detail)
        }
        let shareable = !listing.isPrivate && kept.streamOnly != true
        guard status.streamsNoodlets || shareable else { return nil }
        return Actions(opening: status.streamsNoodlets ? .stream : nil, sharing: shareable ? .share : nil, credit: nil)
    }

    /// A disconnect alone preserves the last listing. Losing access or leaving the
    /// account ends the page, even when the Library window isn't visible.
    func permitsSharedCopy(_ id: UUID) -> Bool {
        guard let status = chats.pairing.status, status.userID != nil, status.hasLibrary,
              status.offersNoodlets, chats.pairing.hub != nil, cache.disabled != true else { return false }
        return cache.noodlets.contains { $0.id == id && $0.share != nil && $0.streamOnly != true }
    }

    func isShared(_ item: LinkItem) -> Bool {
        guard case .noodlet(let id) = item else { return false }
        return cache.noodlets.contains { $0.id == id && $0.share != nil }
    }
}

extension HubSource {
    func permitsSharedCopy(_ id: UUID, on pairing: HubPairing) -> Bool {
        guard let chats = hubs.chats.first(where: { $0.pairing === pairing }) else { return false }
        return library(on: chats).permitsSharedCopy(id)
    }

    func refreshLibrary(on chats: HubChats) {
        guard hubs.chats.contains(where: { $0 === chats }) else { return }
        library(on: chats).followChanges(force: true)
    }

    func noodlet(for item: LibraryListing) -> (chats: HubChats, kept: LinkKeptNoodlet, actions: JoinedLibrary.Actions)? {
        guard item.kind == .noodlet, let chats = hubs.chats.first(where: { $0.spaceKey == item.hub }) else { return nil }
        let library = library(on: chats)
        guard let kept = library.cache.noodlets.first(where: { $0.id == item.id }),
              let actions = library.actions(for: item, kept: kept) else { return nil }
        return (chats, kept, actions)
    }

    func showSharing(for item: LibraryListing, root: FrameworkElement) {
        guard let (chats, kept, actions) = noodlet(for: item), actions.sharing != nil else { return }
        NoodletSharing.show(kept, on: chats, hubs: self, root: root)
    }
}

extension LibraryListing {
    var linkItem: LinkItem {
        switch kind {
        case .noodlet: .noodlet(id)
        case .computer: .computer(id)
        case .browser: .browser(id)
        }
    }

    var kindName: String {
        switch kind {
        case .noodlet: "Noodlet"
        case .computer: "Computer"
        case .browser: "Browser"
        }
    }

    var glyph: String {
        switch kind {
        case .computer: LibrarySection.computers.glyph
        case .browser: LibrarySection.browsers.glyph
        case .noodlet: LibrarySection.category(category ?? LibrarySection.other).glyph
        }
    }
}

extension LibrarySection {
    var sidebarID: String { "shelf/" + title }

    var glyph: String {
        switch self {
        case .recent: "\u{E823}"
        case .computers: "\u{E7F4}"
        case .browsers: "\u{E774}"
        case .privates: "\u{E72E}"
        case .category("games"): "\u{E7FC}"
        case .category("developer"): "\u{E756}"
        case .category("productivity"): "\u{E9D5}"
        case .category("utilities"): "\u{E90F}"
        case .category("data"): "\u{E9D2}"
        case .category("creativity"): "\u{E790}"
        case .category("media"): "\u{E768}"
        case .category("writing"): "\u{E70F}"
        case .category("learning"): "\u{E82D}"
        case .category("lifestyle"): "\u{EB51}"
        default: "\u{E74C}"
        }
    }

    static func windowsShelves(_ items: [LibraryListing]) -> [(section: LibrarySection, items: [LibraryListing])] {
        shelves(items, categories: NoodletManifest.knownCategories)
    }

    static func sidebar(_ items: [LibraryListing]) -> ChatSection? {
        let rows = windowsShelves(items).map { section, items in
            ChatRow(id: section.sidebarID, title: section.title, lastActivity: .distantPast, picture: .person(section.title),
                    isUnread: false, isWorking: false, isPinned: false, isArchived: false, isOwned: true,
                    tip: section.counted(items.count), detail: names(of: items), shelf: .init(section: section, count: items.count))
        }
        return rows.isEmpty ? nil : ChatSection(title: "Library", rows: rows)
    }
}

/// The same cards in a category page, a horizontal shelf or a group of search results.
/// An embedded group takes its items from the Library window and shares its search field.
@MainActor final class LibraryPage {
    let root: ScrollViewer
    enum Layout { case page, shelf, results }
    let section: LibrarySection
    private let layout: Layout
    var move: ((_ down: Bool, _ column: Int) -> Void)?
    var revealInWindow: ((Button) -> Void)?
    private let search: TextBox?
    private let rows: StackPanel
    private let desktop: DesktopSource
    private let hubs: HubSource
    private var columns = 1
    private var buttons: [(id: String, open: Button, pin: Button, share: Button)] = []
    private var items: [LibraryListing] = []
    private var pins: [String]?
    private var names: [String: String] = [:]
    private var metadata: [CustomSpace.Member: String] = [:]
    private var actions: [CustomSpace.Member: JoinedLibrary.Actions] = [:]
    private var assignments: [CustomSpace.Member: AssignedBots] = [:]
    private var screenRevisions: [ObjectIdentifier: Int] = [:]
    private var found: [LibraryListing] = []
    private var appending = false
    private var previews: [Task<Void, Never>] = []
    var back: (() -> Void)?
    var open: ((String) -> Void)?

    init(section: LibrarySection, desktop: DesktopSource, hubs: HubSource, layout: Layout = .page) {
        self.layout = layout
        self.section = section
        self.desktop = desktop
        self.hubs = hubs
        if layout == .page {
            root = Xaml.page("""
            <StackPanel Orientation="Horizontal" Spacing="12">
              <Button x:Name="Back" AutomationProperties.Name="Back to conversations" ToolTipService.ToolTip="Back to conversations">
                <FontIcon Glyph="&#xE72B;" FontSize="16"/>
              </Button>
              <TextBlock x:Name="Title" Style="{StaticResource TitleTextBlockStyle}"/>
            </StackPanel>
            <TextBox x:Name="Search"/>
            <StackPanel x:Name="Rows" Spacing="12"/>
            """, spacing: 16, maxWidth: 1440)
            let search: TextBox = Xaml.find(root, "Search")
            self.search = search
            search.placeholderText = "Search " + section.title
            try? AutomationProperties.setName(search, search.placeholderText)
            (Xaml.find(root, "Title") as TextBlock).text = section.title
        } else {
            let horizontal = layout == .shelf
            root = Xaml.load("""
            <ScrollViewer xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                          HorizontalScrollMode="\(horizontal ? "Enabled" : "Disabled")"
                          HorizontalScrollBarVisibility="\(horizontal ? "Auto" : "Disabled")"
                          HorizontalContentAlignment="Stretch" VerticalScrollMode="Disabled" VerticalScrollBarVisibility="Disabled">
              <StackPanel x:Name="Rows" Spacing="12" Orientation="\(horizontal ? "Horizontal" : "Vertical")"/>
            </ScrollViewer>
            """) as! ScrollViewer
            search = nil
        }
        rows = Xaml.find(root, "Rows")
        if let search {
            Xaml.onClick(root, "Back") { [weak self] _, _ in MainActor.assumeIsolated { self?.back?() } }
            search.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.draw() } }
        }
        root.viewChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.layout == .shelf {
                    if self.root.scrollableWidth - self.root.horizontalOffset <= self.root.viewportWidth { self.appendRows() }
                } else if self.root.scrollableHeight > 0, self.root.scrollableHeight - self.root.verticalOffset <= self.root.viewportHeight {
                    self.appendRows()
                }
            }
        }
        rows.sizeChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.layout != .shelf else { return }
                let count = max(1, Int((self.rows.actualWidth + 12) / 232))
                if count != self.columns { self.columns = count; self.draw() }
            }
        }
    }

    func focusSearch() { _ = try? search?.focus(.keyboard) }
    func hide() {
        previews.forEach { $0.cancel() }
        previews.removeAll()
    }

    func refresh(in space: DesktopSpace, group: [LibraryListing]? = nil) {
        guard let shelf = group.map({ (section: section, items: $0) })
                ?? LibrarySection.windowsShelves(space.library).first(where: { $0.section == section })
        else { back?(); return }
        let names = Dictionary(space.hubs.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        var metadata: [CustomSpace.Member: String] = [:]
        var assignments: [CustomSpace.Member: AssignedBots] = [:]
        var revisions: [ObjectIdentifier: Int] = [:]
        var actions: [CustomSpace.Member: JoinedLibrary.Actions] = [:]
        let listed = Dictionary(shelf.items.map { ($0.pin, $0) }, uniquingKeysWith: { first, _ in first })
        for chats in hubs.hubs.chats {
            guard let key = chats.spaceKey else { continue }
            switch section {
            case .computers:
                revisions[chats.id] = hubs.library(on: chats).screens.revision
                for pc in chats.computers { metadata[CustomSpace.Member(hub: key, id: pc.id)] = pc.state }
                for (id, users) in chats.assignments(.computer) { assignments[.init(hub: key, id: id)] = users }
            case .browsers:
                for browser in chats.browsers where browser.paused { metadata[CustomSpace.Member(hub: key, id: browser.id)] = "Paused for bots" }
                for (id, users) in chats.assignments(.browser) { assignments[.init(hub: key, id: id)] = users }
            default:
                let library = hubs.library(on: chats)
                for item in library.cache.noodlets {
                    let pin = CustomSpace.Member(hub: key, id: item.id)
                    guard let listing = listed[pin] else { continue }
                    actions[pin] = library.actions(for: listing, kept: item)
                    if item.share == nil { metadata[pin] = item.pictureRevision }
                }
            }
        }
        guard items != shelf.items || pins != space.pins || names != self.names || metadata != self.metadata
            || revisions != screenRevisions || assignments != self.assignments || actions != self.actions else { return }
        self.actions = actions
        self.assignments = assignments
        screenRevisions = revisions
        self.metadata = metadata
        items = shelf.items
        pins = space.pins
        self.names = names
        draw()
    }

    /// Arrows stay in the row or column. Stepping into a shorter last row lands on its last card.
    static func step(_ key: Int, from index: Int, count: Int, columns: Int) -> Int? {
        guard columns > 0, (0..<count).contains(index) else { return nil }
        switch key {
        case 0x25 where index % columns > 0: return index - 1
        case 0x27 where index % columns < columns - 1 && index + 1 < count: return index + 1
        case 0x26 where index >= columns: return index - columns
        case 0x28 where index / columns < (count - 1) / columns: return min(index + columns, count - 1)
        default: return nil
        }
    }

    var focusedColumn: Int? {
        guard let index = buttons.firstIndex(where: { $0.open.focusState != .unfocused || $0.pin.focusState != .unfocused || $0.share.focusState != .unfocused }) else { return nil }
        return layout == .shelf ? index : index % columns
    }

    func focus(column: Int, lastRow: Bool) {
        guard !found.isEmpty else { return }
        let start = layout == .results && lastRow ? (found.count - 1) / columns * columns : 0
        let index = min(start + column, found.count - 1)
        if index >= buttons.count { appendRows(through: index) }
        _ = try? buttons[index].open.focus(.keyboard)
    }

    func extendResults(in viewer: ScrollViewer) {
        guard layout == .results, buttons.count < found.count, let transform = try? root.transformToVisual(viewer),
              let point = try? transform.transformPoint(.init(x: 0, y: 0)),
              Double(point.y) + root.actualHeight < viewer.viewportHeight * 2 else { return }
        appendRows()
    }

    private func reveal(_ button: Button) {
        revealInWindow?(button)
        if layout == .shelf {
            guard let transform = try? button.transformToVisual(root),
                  let point = try? transform.transformPoint(.init(x: 0, y: 0)) else { return }
            let left = Double(point.x)
            let delta = left < 8 ? left - 8 : max(0, left + button.actualWidth + 8 - root.viewportWidth)
            if delta != 0 { _ = try? root.changeView(max(0, root.horizontalOffset + delta), nil, nil, true) }
            return
        }
        guard layout == .page else { return }
        Self.reveal(button, in: root)
    }

    static func reveal(_ button: Button, in root: ScrollViewer) {
        guard let transform = try? button.transformToVisual(root),
              let point = try? transform.transformPoint(.init(x: 0, y: 0)) else { return }
        let top = Double(point.y), bottom = top + button.actualHeight
        let delta = top < 12 ? top - 12 : max(0, bottom + 12 - root.viewportHeight)
        if delta != 0 { _ = try? root.changeView(nil, max(0, root.verticalOffset + delta), nil, true) }
    }

    private func draw() {
        hide()
        let focused = buttons.firstIndex { $0.open.focusState != .unfocused || $0.pin.focusState != .unfocused || $0.share.focusState != .unfocused }
        let previous = focused.map { buttons[$0] }
        let onPin = previous.map { $0.pin.focusState != .unfocused } == true
        let onShare = previous.map { $0.share.focusState != .unfocused } == true
        buttons.removeAll()
        rows.children.clear()
        let query = search?.text ?? ""
        found = query.isEmpty ? items : items.filter { SearchQuery.matches(query, [$0.title, $0.detail, names[$0.hub ?? ""]]) }
        if found.isEmpty { rows.children.append(MessageText.plain("No matches.")); return }
        if let previous, let focused {
            let index = found.firstIndex { $0.sidebarID == previous.id } ?? min(focused, found.count - 1)
            appendRows(through: index)
            let next = buttons[index]
            _ = try? (onPin && pins != nil ? next.pin : onShare && next.share.visibility == .visible ? next.share : next.open).focus(.keyboard)
        } else {
            appendRows()
        }
    }

    /// Create complete rows a viewport ahead. A search always uses the whole shelf, including cards not yet drawn.
    static func batchEnd(start: Int, count: Int, columns: Int, height: Double, through index: Int) -> Int {
        let rows = max(8, Int(height / 160) + 3)
        return min(count, max(start + columns * rows, (index / columns + 1) * columns))
    }

    private func appendRows(through index: Int = 0) {
        let first = buttons.count
        guard !appending, first < found.count else { return }
        appending = true
        defer { appending = false }
        let end = Self.batchEnd(start: first, count: found.count, columns: columns, height: root.viewportHeight, through: index)
        var pictures: [(JoinedLibrary, LibraryListing, Grid)] = []
        let widths = String(repeating: #"<ColumnDefinition Width="*"/>"#, count: columns)
        for start in stride(from: first, to: end, by: columns) {
            let line = Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" ColumnSpacing="12">
              <Grid.ColumnDefinitions>\(widths)</Grid.ColumnDefinitions>
            </Grid>
            """) as! Grid
            if layout == .shelf { line.width = 220 }
            rows.children.append(line)
            for (index, item) in found[start...].prefix(columns).enumerated() {
                let card = tile(item)
                try? Grid.setColumn(card, Int32(index))
                line.children.append(card)
                if item.kind == .computer || (item.kind == .noodlet && metadata[item.pin] != nil),
                   let chats = hubs.hubs.chats.first(where: { $0.spaceKey == item.hub }) {
                    pictures.append((hubs.library(on: chats), item, Xaml.find(card, "Preview")))
                }
            }
        }
        guard !pictures.isEmpty else { return }
        previews.append(Task {
            for (library, item, preview) in pictures {
                guard !Task.isCancelled else { return }
                if item.kind == .computer {
                    await library.screen(item.id) { data in
                        if preview.children.size > 1 { preview.children.removeAt(1) }
                        if let data, let image = ScreenPicture.image(data) { preview.children.append(image) }
                    }
                } else if let file = await library.cache.pictureFile(of: item.id), !Task.isCancelled,
                          let image: Grid = Xaml.words("""
                    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                      <Image Stretch="UniformToFill"><Image.Source>
                        <BitmapImage UriSource="\(MessageText.escaped(file.absoluteString))" DecodePixelWidth="480"/>
                      </Image.Source></Image>
                    </Grid>
                    """) {
                    preview.children.append(image)
                }
            }
        })
    }

    private func tile(_ item: LibraryListing) -> Grid {
        let pinned = pins?.contains(item.sidebarID) == true
        let pinAction = pinned ? "Unpin" : "Pin"
        let action = actions[item.pin]
        let tile = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Button x:Name="Primary" Padding="0" CornerRadius="8" HorizontalAlignment="Stretch" HorizontalContentAlignment="Stretch">
            <StackPanel>
              <Grid x:Name="Preview" Height="112" CornerRadius="8,8,0,0" Background="{ThemeResource SubtleFillColorSecondaryBrush}">
                <FontIcon Glyph="\(item.glyph)" FontSize="40" Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}"/>
              </Grid>
              <StackPanel Margin="12,10,48,12" Spacing="3">
                <TextBlock x:Name="Name" TextWrapping="NoWrap" MaxLines="1" TextTrimming="CharacterEllipsis" Style="{StaticResource BodyStrongTextBlockStyle}"/>
                <TextBlock x:Name="Detail" TextWrapping="NoWrap" MaxLines="1" TextTrimming="CharacterEllipsis" Style="{StaticResource CaptionTextBlockStyle}"
                           Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              </StackPanel>
            </StackPanel>
          </Button>
          <Button x:Name="Share" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="8" Padding="8,4" Visibility="Collapsed"
                  Background="{ThemeResource SolidBackgroundFillColorBaseBrush}"/>
          <Button x:Name="Pin" HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,10,14" Width="32" Height="32" ToolTipService.ToolTip="\(pinAction)"
                  Visibility="Collapsed" Padding="0"><FontIcon x:Name="Icon" FontSize="15"/></Button>
        </Grid>
        """) as! Grid
        let status = item.kind == .noodlet ? nil : metadata[item.pin]
        let detail = [action?.credit, names[item.hub ?? ""], item.isPrivate ? "Private" : status].compactMap { $0 }.joined(separator: " · ")
        (Xaml.find(tile, "Name") as TextBlock).text = item.title
        (Xaml.find(tile, "Detail") as TextBlock).text = detail
        let button: Button = Xaml.find(tile, "Primary")
        let assigned = assignments[item.pin]
        let label = [action?.primary ?? "Open", item.title, item.kindName.lowercased(), detail].joined(separator: ", ")
        try? ToolTipService.setToolTip(button, [item.title, detail, assigned?.users.usage].compactMap { $0 }.joined(separator: "\n"))
        try? AutomationProperties.setName(button, assigned?.label(label) ?? label)
        if let assigned {
            let badge = Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" IsHitTestVisible="False"
                  HorizontalAlignment="Right" VerticalAlignment="Top" Margin="8" Padding="2,2,5,2" CornerRadius="16"
                  Background="{ThemeResource SolidBackgroundFillColorBaseBrush}"/>
            """) as! Grid
            badge.children.append(assigned.faces())
            tile.children.append(badge)
        }
        let pin: Button = Xaml.find(tile, "Pin")
        let share: Button = Xaml.find(tile, "Share")
        if let sharing = action?.sharing, sharing != .details || action?.canOpen == true {
            let title = sharing.rawValue
            share.visibility = .visible
            share.content = title
            try? AutomationProperties.setName(share, title + " " + item.title)
            share.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated {
                guard let self else { return }
                self.hubs.showSharing(for: item, root: self.root)
            } }
        }
        let index = buttons.count
        buttons.append((item.sidebarID, button, pin, share))
        for control in [button, pin, share] {
            control.previewKeyDown.addHandler { [weak self] _, args in
                MainActor.assumeIsolated {
                    guard let self, let args else { return }
                    let key = Int(args.key.rawValue)
                    let width = self.layout == .shelf ? self.found.count : self.columns
                    guard let next = Self.step(key, from: index, count: self.found.count, columns: width) else {
                        if let move = self.move, key == 0x26 || key == 0x28 {
                            args.handled = true
                            move(key == 0x28, index % width)
                        }
                        return
                    }
                    args.handled = true
                    if next >= self.buttons.count { self.appendRows(through: next) }
                    _ = try? self.buttons[next].open.focus(.keyboard)
                }
            }
            control.gotFocus.addHandler { [weak self, weak button] _, _ in
                Task { @MainActor in
                    guard let self, let button, self.buttons.indices.contains(index), self.buttons[index].open === button else { return }
                    self.reveal(button)
                }
            }
        }
        button.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated {
            guard let self else { return }
            if action?.canOpen == false { self.hubs.showSharing(for: item, root: self.root) }
            else { self.open?(item.sidebarID) }
        } }
        if pins != nil {
            pin.visibility = .visible
            (Xaml.find(tile, "Icon") as FontIcon).glyph = pinned ? "\u{E77A}" : "\u{E718}"
            try? AutomationProperties.setName(pin, pinAction + " " + item.title)
            pin.click.addHandler { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    do { try await self.desktop.setPinned(!pinned, item.sidebarID) }
                    catch { await Dialog.tell("Couldn’t change pin", error.localizedDescription, over: self.root) }
                }
            }
        }
        return tile
    }
}
