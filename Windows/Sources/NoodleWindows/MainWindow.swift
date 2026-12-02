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

    init(source: ChatSource) {
        self.source = source
        let root = Xaml.load(Self.shell) as! Grid
        navigation = Xaml.find(root, "Navigation")
        titleBar = Xaml.find(root, "TitleBar")
        conversation = ConversationPane(source: source)
        navigation.content = conversation.root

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
        window.closed.addHandler { [notifier] _, _ in MainActor.assumeIsolated { notifier.remove() } }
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
        selection = nil
        select(chat)
        fillPane()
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
        let sections = source.sections, archived = source.archived
        if sections != self.sections || archived != self.archived {
            self.sections = sections
            self.archived = archived
            fillPane()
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

    private func select(_ id: String) {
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
        for section in sections {
            let heading = NavigationViewItemHeader()
            heading.content = section.title
            items.append(heading)
            for row in section.rows {
                let item = item(for: row)
                first = first ?? (row.id, item)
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
        } else if let first {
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
        add(chat.isArchived ? "Unarchive" : "Archive") { [source] in try await source.setArchived(!chat.isArchived, id) }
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
                      IsSettingsVisible="False" IsBackButtonVisible="Collapsed" IsPaneToggleButtonVisible="False"/>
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
