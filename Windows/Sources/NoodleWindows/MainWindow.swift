import Foundation
import HubLink
import NoodleCore
import UWP
import WinAppSDK
import WindowsFoundation
import WinSDK
import WinUI

/// The one window: WinUI's title bar drawn into the window over Mica, the bots and groups in a NavigationView's
/// pane, and the selected conversation beside it; or, before this PC joined a Hub, the page that joins one. The theme
/// follows Windows' light or dark mode.
@MainActor final class MainWindow {
    private let window = Window()
    private let source: ChatSource
    private let titleBar: TitleBar
    private let navigation: NavigationView
    private let conversation: ConversationPane
    private var joinPage: JoinPage?
    private var sections: [ChatSection] = []
    private var archived: [ChatRow] = []
    private var selection: String?
    private var archivedItem: NavigationViewItem?
    private let notifier = Notifier()
    private var badgeCount = 0
    private let search: TextBox
    /// What the search box says, and the messages the Hubs found for it.
    private var searchText = ""
    private var foundMessages: [HubSource.MessageResult] = []
    private var searching: Task<Void, Never>?
    private var card: ProfileCard?
    private var work: WorkViews?
    private var awayItem: NavigationViewItem?
    /// A conversation to open once the Hub lists it, such as a bot just made.
    private var pending: String?

    init(source: ChatSource) {
        self.source = source
        let root = Xaml.load(Self.shell) as! Grid
        navigation = Xaml.find(root, "Navigation")
        titleBar = Xaml.find(root, "TitleBar")
        conversation = ConversationPane(source: source)
        navigation.content = conversation.root
        search = Xaml.find(root, "Search")

        window.title = "Noodle"
        window.systemBackdrop = MicaBackdrop()
        window.extendsContentIntoTitleBar = true
        window.content = root
        try? window.setTitleBar(titleBar)
        titleBar.paneToggleRequested.addHandler { [navigation] _, _ in navigation.isPaneOpen.toggle() }
        navigation.selectionChanged.addHandler { [weak self] _, args in
            guard let item = args?.selectedItem as? ConversationItem else { return }
            MainActor.assumeIsolated { self?.select(item.conversationID) }
        }
        source.changed = { [weak self] in self?.refresh() }
        window.activated.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.source.isOnScreen = args?.windowActivationState != .deactivated
            }
        }
        conversation.pickFiles = { [window] in await Self.pickFiles(for: window) }
        source.onReply = { [weak self] reply in
            guard let self, !(Keyboard.isAppInFront && reply.chat == self.selection) else { return }
            self.notifier.post(reply)
        }
        notifier.opened = { [weak self] chat in self?.open(chat) }
        if let hubs = source as? HubSource {
            // Making and changing bots and groups, and searching them, are a Hub's.
            let work = WorkViews(hubs: hubs, root: root)
            work.opened = { [weak self] chat in self?.open(chat) }
            self.work = work
            let card = ProfileCard(hubs: hubs, root: root, work: work) { [window] in await Self.pickPicture(for: window) }
            card.opened = { [weak self] chat in self?.open(chat) }
            self.card = card
            for name in ["Tasks", "Tools", "Away"] { (Xaml.find(root, name) as NavigationViewItem).visibility = .visible }
            awayItem = Xaml.find(root, "Away")
            conversation.showProfile = { [card] id, target in card.show(id, at: target) }
            (Xaml.find(root, "NewBot") as NavigationViewItem).visibility = .visible
            (Xaml.find(root, "NewGroup") as NavigationViewItem).visibility = .visible
            search.visibility = .visible
            search.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.searchChanged() } }
            navigation.itemInvoked.addHandler { [card] _, args in
                MainActor.assumeIsolated {
                    // The footer's items, by their names in the markup.
                    switch (args?.invokedItemContainer as? FrameworkElement)?.name {
                    case "NewBot": card.newBot()
                    case "NewGroup": card.newGroup()
                    case "Tasks": Task { @MainActor in await work.showTasks() }
                    case "Tools": Task { @MainActor in await work.showTools() }
                    case "Away": Task { @MainActor in if hubs.ownerAway == nil { await work.setAway() } else { await work.back() } }
                    default: break
                    }
                }
            }
        }
        window.closed.addHandler { [notifier] _, _ in MainActor.assumeIsolated { notifier.remove() } }
        // The app's icon on its title bar, taskbar button and Alt+Tab.
        if let handle {
            for (kind, small) in [(ICON_BIG, false), (ICON_SMALL, true)] {
                if let icon = Notifier.appIcon(small: small) {
                    SendMessageW(handle, UINT(WM_SETICON), WPARAM(kind), LPARAM(Int(bitPattern: UnsafeRawPointer(icon))))
                }
            }
        }
        if let hubs = source as? HubSource, !hubs.hasHubs {
            let page = JoinPage(hubs: hubs) { [weak self] in self?.joined() }
            joinPage = page
            (Xaml.find(root, "JoinHost") as Grid).children.append(page.root)
            navigation.visibility = .collapsed
            titleBar.isPaneToggleButtonVisible = false
        }
        refresh()
    }

    func activate() { try? window.activate() }

    /// The window's own handle, for what only Win32 offers, such as the taskbar badge. Windows App SDK's window
    /// IDs are their handles.
    private var handle: HWND? { window.appWindow.flatMap { HWND(bitPattern: UInt($0.id.value)) } }

    /// Brings the window forward, back from the taskbar if need be, on the conversation a notification was about.
    private func open(_ chat: String?) {
        if let handle {
            if IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
            SetForegroundWindow(handle)
        }
        try? window.activate()
        guard let chat, chat != selection else { return }
        guard source.chat(chat) != nil else {
            pending = chat
            return
        }
        selection = nil
        select(chat)
        fillPane()
    }

    /// A picture for a bot's icon, from Windows App SDK's picker.
    private static func pickPicture(for window: Window) async -> URL? {
        guard let id = window.appWindow?.id else { return nil }
        let picker = FileOpenPicker(id)
        for type in [".png", ".jpg", ".jpeg", ".gif", ".heic", ".webp"] { picker.fileTypeFilter.append(type) }
        guard let picked = try? await picker.pickSingleFileAsync().get() else { return nil }
        return picked.path.isEmpty ? nil : URL(fileURLWithPath: picked.path)
    }

    /// Windows App SDK's own picker, which an app without a package can use given its window.
    private static func pickFiles(for window: Window) async -> [URL] {
        guard let id = window.appWindow?.id else { return [] }
        let picker = FileOpenPicker(id)
        picker.fileTypeFilter.append("*")
        guard let picked = try? await picker.pickMultipleFilesAsync().get() else { return [] }
        return (0..<picked.size).compactMap { picked.getAt($0)?.path }.map { URL(fileURLWithPath: $0) }
    }

    /// Off the join page, onto the Hub's bots and groups.
    private func joined() {
        joinPage?.root.visibility = .collapsed
        joinPage = nil
        navigation.visibility = .visible
        titleBar.isPaneToggleButtonVisible = true
        refresh()
    }

    /// Draws what changed: the sidebar when its rows did, and the conversation on screen.
    private func refresh() {
        guard joinPage == nil else { return }
        // Windows does not always say when the window goes to the background, such as when it is minimized.
        source.isOnScreen = Keyboard.isAppInFront
        let sections = shownSections, archived = isSearching ? [] : source.archived
        // A conversation deleted, here or elsewhere, gives way to the first.
        if let selection, source.chat(selection) == nil, pending == nil {
            self.selection = nil
            self.sections = []
        }
        if sections != self.sections || archived != self.archived {
            self.sections = sections
            self.archived = archived
            fillPane()
        }
        if let hubs = source as? HubSource, let awayItem {
            let away = hubs.ownerAway
            awayItem.content = away == nil ? "Set Away…" : "I’m Back"
            try? ToolTipService.setToolTip(awayItem, away.map { "Away until \($0.until.formatted(date: .omitted, time: .shortened))" })
        }
        let unread = source.unreadCount
        if unread != badgeCount {
            badgeCount = unread
            if let handle { notifier.setBadge(unread, on: handle) }
        }
        if let selection, let chat = source.chat(selection) {
            conversation.show(chat)
        } else if sections.isEmpty && archived.isEmpty {
            selection = nil
            source.show(nil)
            let empty = source.emptyState
            conversation.showProblem(empty.title, detail: empty.detail)
        }
    }

    // MARK: Search

    private var isSearching: Bool { ConversationSearch(searchText) != nil }

    /// The sidebar: every bot and group, or while searching those found, then the messages found.
    private var shownSections: [ChatSection] {
        guard isSearching, let hubs = source as? HubSource else { return source.sections }
        let found = hubs.sections(matching: searchText)
        return foundMessages.isEmpty ? found : found + [ChatSection(title: "Messages", rows: foundMessages.map(\.row))]
    }

    /// Bots and groups filter as the words are typed; the Hubs are asked for messages once typing pauses.
    private func searchChanged() {
        searchText = search.text
        foundMessages = []
        searching?.cancel()
        refresh()
        guard isSearching, let hubs = source as? HubSource else { return }
        let text = searchText
        searching = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let found = await hubs.messages(matching: text)
            guard !Task.isCancelled, text == searchText else { return }
            foundMessages = found
            refresh()
        }
    }

    private static func opensOnItsOwn(_ id: String) -> Bool { id.hasPrefix("approval/") || id.hasPrefix("task/") }

    private func select(_ id: String) {
        // A message found opens its conversation.
        if let found = foundMessages.first(where: { $0.row.id == id }) { return select(found.chat) }
        // A held call or a task opens on its own, and the conversation on screen stays.
        if let hubs = source as? HubSource, let work, Self.opensOnItsOwn(id) {
            let held = hubs.held(id), task = hubs.task(id)
            sections = []
            refresh()
            Task { @MainActor in
                if let held { await work.showApproval(held) } else if let task { await work.showTask(task) }
            }
            return
        }
        guard id != selection else { return }
        selection = id
        source.show(id)
        if let chat = source.chat(id) { conversation.show(chat) }
    }

    /// The sidebar again, keeping the conversation on screen selected, or the first when it is gone.
    private func fillPane() {
        let items = navigation.menuItems!
        let archivedWasOpen = archivedItem?.isExpanded == true
        items.clear()
        var first: (String, NavigationViewItem)?, selected: NavigationViewItem?
        if let pending, (sections.flatMap(\.rows) + archived).contains(where: { $0.id == pending }) {
            selection = pending
            self.pending = nil
            source.show(pending)
        }
        for section in sections {
            let heading = NavigationViewItemHeader()
            heading.content = section.title
            items.append(heading)
            for row in section.rows {
                let item = item(for: row)
                // The first conversation, not a held call or a task, which open on their own.
                if !Self.opensOnItsOwn(row.id) { first = first ?? (row.id, item) }
                if row.id == selection { selected = item }
                items.append(item)
            }
        }
        // Archived bots and groups last, folded away until opened.
        if !archived.isEmpty {
            let parent = NavigationViewItem()
            parent.content = "Archived"
            parent.selectsOnInvoked = false
            parent.icon = Xaml.load(#"<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE7B8;"/>"#) as? IconElement
            for row in archived {
                let item = item(for: row)
                if row.id == selection { selected = item }
                parent.menuItems.append(item)
            }
            archivedItem = parent
            items.append(parent)
            // Open while it was, or while it holds the conversation on screen; set once it is in the list.
            parent.isExpanded = archivedWasOpen || archived.contains { $0.id == selection }
        } else {
            archivedItem = nil
        }
        if let selected {
            navigation.selectedItem = selected
        } else if let first, !isSearching || selection == nil {
            selection = nil
            navigation.selectedItem = first.1
            select(first.0)
        }
    }

    private func item(for chat: ChatRow) -> NavigationViewItem {
        let item = ConversationItem(conversationID: chat.id)
        // The picture, the name, and on its right when anything was last said there.
        let row = Xaml.load(Self.row) as! Grid
        (Xaml.find(row, "Title") as TextBlock).text = chat.title
        (Xaml.find(row, "Time") as TextBlock).text = SidebarTimestamp.text(for: chat.lastActivity)
        item.content = row
        // Screen readers say the name alone, as they did when it was the row's only content.
        try? AutomationProperties.setName(item, chat.title)
        // The bot's picture, or for a group the People glyph on a gradient, before the name.
        (Xaml.find(row, "Picture") as Grid).children.append(BotAvatar.element(chat.picture, name: chat.title, size: 24))
        if chat.isUnread { item.infoBadge = InfoBadge() }
        (Xaml.find(row, "Working") as Grid).visibility = chat.isWorking ? .visible : .collapsed
        if source.canOrganize { item.contextFlyout = menu(for: chat) }
        if !chat.tip.isEmpty { try? ToolTipService.setToolTip(item, chat.tip) }
        return item
    }

    /// Pin or Unpin, then Archive or Unarchive, as the Mac's sidebar offers them.
    private func menu(for chat: ChatRow) -> MenuFlyout {
        let menu = MenuFlyout()
        func add(_ title: String, _ work: @escaping @MainActor () async throws -> Void) {
            let item = MenuFlyoutItem()
            item.text = title
            item.click.addHandler { [weak self] _, _ in
                Task { @MainActor in
                    do { try await work() } catch { self?.conversation.showFailure(error.localizedDescription) }
                }
            }
            menu.items.append(item)
        }
        let id = chat.id
        if !chat.isArchived {
            add(chat.isPinned ? "Unpin" : "Pin") { [source] in try await source.setPinned(!chat.isPinned, id) }
        }
        // A bot someone shared is theirs to archive.
        if chat.isOwned {
            add(chat.isArchived ? "Unarchive" : "Archive") { [source] in try await source.setArchived(!chat.isArchived, id) }
        }
        return menu
    }

    private static let row = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="8">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <Grid x:Name="Picture" Width="24" Height="24" VerticalAlignment="Center"/>
      <TextBlock x:Name="Title" Grid.Column="1" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
      <Grid x:Name="Working" Grid.Column="2" VerticalAlignment="Center" Visibility="Collapsed">
        <ProgressRing IsActive="True" Width="14" Height="14" AutomationProperties.Name="Working"/>
      </Grid>
      <TextBlock x:Name="Time" Grid.Column="3" Style="{StaticResource CaptionTextBlockStyle}" VerticalAlignment="Center"
                 Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
    </Grid>
    """

    private static let shell = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <TitleBar x:Name="TitleBar" Title="Noodle" IsBackButtonVisible="False" IsPaneToggleButtonVisible="True"/>
      <NavigationView x:Name="Navigation" Grid.Row="1" PaneDisplayMode="Left" OpenPaneLength="280"
                      IsSettingsVisible="False" IsBackButtonVisible="Collapsed" IsPaneToggleButtonVisible="False">
        <NavigationView.PaneCustomContent>
          <TextBox x:Name="Search" PlaceholderText="Search" Margin="12,4,12,8" Visibility="Collapsed"
                   AutomationProperties.Name="Search"/>
        </NavigationView.PaneCustomContent>
        <NavigationView.FooterMenuItems>
          <NavigationViewItem x:Name="NewBot" Content="New Bot" SelectsOnInvoked="False" Visibility="Collapsed">
            <NavigationViewItem.Icon><FontIcon Glyph="&#xE710;"/></NavigationViewItem.Icon>
          </NavigationViewItem>
          <NavigationViewItem x:Name="NewGroup" Content="New Group" SelectsOnInvoked="False" Visibility="Collapsed">
            <NavigationViewItem.Icon><FontIcon Glyph="&#xE902;"/></NavigationViewItem.Icon>
          </NavigationViewItem>
          <NavigationViewItem x:Name="Tasks" Content="Tasks" SelectsOnInvoked="False" Visibility="Collapsed">
            <NavigationViewItem.Icon><FontIcon Glyph="&#xE9D5;"/></NavigationViewItem.Icon>
          </NavigationViewItem>
          <NavigationViewItem x:Name="Tools" Content="Tools" SelectsOnInvoked="False" Visibility="Collapsed">
            <NavigationViewItem.Icon><FontIcon Glyph="&#xE90F;"/></NavigationViewItem.Icon>
          </NavigationViewItem>
          <NavigationViewItem x:Name="Away" Content="Set Away…" SelectsOnInvoked="False" Visibility="Collapsed">
            <NavigationViewItem.Icon><FontIcon Glyph="&#xE708;"/></NavigationViewItem.Icon>
          </NavigationViewItem>
        </NavigationView.FooterMenuItems>
      </NavigationView>
      <Grid x:Name="JoinHost" Grid.Row="1"/>
    </Grid>
    """
}

/// A sidebar row that knows its conversation, so a selection finds it without boxing an ID into Tag.
private final class ConversationItem: NavigationViewItem {
    let conversationID: String

    init(conversationID: String) {
        self.conversationID = conversationID
        super.init()
    }
}

/// Loads markup with XAML's own parser, so styles and theme resources resolve as in a XAML file.
enum Xaml {
    static func load(_ markup: String) -> Any { try! XamlReader.load(markup)! }

    static func find<Element>(_ root: FrameworkElement, _ name: String) -> Element {
        try! root.findName(name) as! Element
    }
}
