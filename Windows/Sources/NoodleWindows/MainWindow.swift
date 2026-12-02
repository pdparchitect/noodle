import Foundation
import HubLink
import NoodleCore
import UWP
import WinAppSDK
import WindowsFoundation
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
    private var selection: String?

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
        let sections = source.sections
        if sections != self.sections {
            self.sections = sections
            fillPane()
        }
        if let selection, let chat = source.chat(selection) {
            conversation.show(chat)
        } else if sections.isEmpty {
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
        if !chat.tip.isEmpty { try? ToolTipService.setToolTip(item, chat.tip) }
        return item
    }

    private static let row = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="8">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <Grid x:Name="Picture" Width="24" Height="24" VerticalAlignment="Center"/>
      <TextBlock x:Name="Title" Grid.Column="1" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
      <TextBlock x:Name="Time" Grid.Column="2" Style="{StaticResource CaptionTextBlockStyle}" VerticalAlignment="Center"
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
