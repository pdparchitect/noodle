import Foundation
import HubClient
import HubLink
import WindowsFoundation
import WinUI

/// The open tasks shared by this PC and joined Hubs. A reply belongs to the task's conversation,
/// which can be a group rather than the bot's own conversation.
@MainActor final class TasksPage {
    let root: ScrollViewer
    var opened: ((String, UUID?) -> Void)?
    var back: (() -> Void)?
    private let runtime: LocalRuntime
    private let hubs: HubSource
    private let search: TextBox, filter: ComboBox, grouping: ComboBox
    private let rows: StackPanel
    private var entries: [Entry] = []
    private var drafts: [String: String] = [:]
    private var sending: Set<String> = []
    private var selected: String?

    struct Entry: Equatable {
        let task: LinkTask
        let bot: String
        let place: String
        let chat: String
        let title: String
        let isGroup: Bool
        let status: String

        var destination: String {
            isGroup ? "everyone in \(title) · \(place)" : "\(title) · \(place)"
        }

        func section(_ grouping: Int32) -> String {
            switch grouping {
            case 1: bot
            case 2: place
            case 3: status
            default: title
            }
        }

        func open(using action: ((String, UUID?) -> Void)?) {
            action?(chat, task.messageID)
        }

        var key: String { "\(chat)/\(task.id)" }
        var waiting: Bool { task.state == .waiting && task.waitingOn == .you }
    }

    init(runtime: LocalRuntime, hubs: HubSource) {
        self.runtime = runtime
        self.hubs = hubs
        root = Xaml.page(Self.layout, spacing: 16)
        search = Xaml.find(root, "SearchTasks")
        filter = Xaml.find(root, "Filter")
        grouping = Xaml.find(root, "Grouping")
        rows = Xaml.find(root, "Rows")
        for name in ["All Open", "Waiting on Me", "In Progress", "Waiting"] { filter.items.append(name) }
        for name in ["Conversation", "Bot", "Place", "State"] { grouping.items.append(name) }
        filter.selectedIndex = 0
        grouping.selectedIndex = 0
        for box in [filter, grouping] {
            box.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.draw() } }
        }
        search.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.draw() } }
        (Xaml.find(root, "Back") as Button).click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.back?() } }
    }

    func focusSearch() { _ = try? search.focus(.keyboard) }

    private func currentEntries() -> [Entry] {
        var result: [Entry] = []
        func collect(_ bots: [LinkBot], groups: [LinkGroup], on chats: HubChats?) {
            for bot in bots where bot.archivedAt == nil {
                for task in bot.tasks {
                    let thread: HubThread
                    if let group = groups.first(where: { $0.id == task.conversationID }) {
                        thread = .group(group)
                    } else if bot.conversationID == task.conversationID {
                        thread = .bot(bot)
                    } else { continue }
                    let status: String
                    switch (task.state, task.waitingOn) {
                    case (.open, _): status = "In Progress"
                    case (.waiting, .you?): status = "Waiting on Me"
                    case (.waiting, .bot(let id)?): status = "Waiting on \(bots.first { $0.id == id }?.draft.name ?? "a bot")"
                    case (.waiting, nil): status = "Waiting"
                    }
                    let id = chats.map { HubSource.id(HubList.Row(chats: $0, thread: thread).id) } ?? task.conversationID.uuidString
                    result.append(Entry(task: task, bot: bot.draft.name, place: chats?.hubName ?? "This PC",
                                        chat: id, title: thread.name, isGroup: thread.bot == nil, status: status))
                }
            }
        }
        collect(runtime.bots, groups: runtime.groups, on: nil)
        for chats in hubs.hubs.chats { collect(chats.bots, groups: chats.groups, on: chats) }
        return result.sorted { $0.waiting != $1.waiting ? $0.waiting : LinkTask.precedes($0.task, $1.task) }
    }

    func refresh(focusing task: UUID? = nil) {
        let current = currentEntries()
        guard task != nil || current != entries || rows.children.size == 0 else { return }
        entries = current
        if let task {
            search.text = ""
            filter.selectedIndex = 0
            selected = entries.first(where: { $0.task.id == task })?.key
        }
        draw()
    }

    private func draw() {
        let term = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = entries.filter { entry in
            term.isEmpty || [entry.task.title, entry.task.note ?? "", entry.bot, entry.title, entry.place]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
        func count(_ name: String, _ value: Int) { (Xaml.find(root, name) as TextBlock).text = String(value) }
        count("Open", matching.count)
        count("Mine", matching.filter(\.waiting).count)
        count("Others", matching.filter { $0.task.state == .waiting && !$0.waiting }.count)
        let shown = matching.filter { entry in
            switch filter.selectedIndex {
            case 1: entry.waiting
            case 2: entry.task.state == .open
            case 3: entry.task.state == .waiting
            default: true
            }
        }
        rows.children.clear()
        if shown.isEmpty {
            let empty = Xaml.load(Self.empty) as! StackPanel
            (Xaml.find(empty, "EmptyTitle") as TextBlock).text = entries.isEmpty ? "No open tasks" : "No matching tasks"
            (Xaml.find(empty, "Hint") as TextBlock).text = entries.isEmpty
                ? "When your bots take on tasks, you can follow their progress and reply here."
                : "Try another search or choose All Open."
            rows.children.append(empty)
            return
        }
        var titles: [String] = [], sections: [String: [Entry]] = [:]
        for entry in shown {
            let name = entry.section(grouping.selectedIndex)
            if sections[name] == nil { titles.append(name) }
            sections[name, default: []].append(entry)
        }
        for title in titles {
            let heading = Xaml.load(#"<TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{StaticResource BodyStrongTextBlockStyle}" Margin="0,8,0,2" TextWrapping="Wrap"/>"#) as! TextBlock
            heading.text = title
            rows.children.append(heading)
            for entry in sections[title] ?? [] { rows.children.append(card(entry)) }
        }
    }

    private func card(_ entry: Entry) -> Grid {
        let card = Xaml.load(Self.row) as! Grid
        let key = entry.key
        let title = MarkdownPlainText.convert(entry.task.title)
        let button: Button = Xaml.find(card, "Task")
        try? AutomationProperties.setName(button, "\(title), \(entry.destination)")
        (Xaml.find(card, "Title") as TextBlock).text = title
        (Xaml.find(card, "Info") as TextBlock).text = "\(entry.bot) · \(entry.place) · \(entry.status)"
        (Xaml.find(card, "Updated") as TextBlock).text = SidebarTimestamp.text(for: entry.task.updatedAt)
        let detail: StackPanel = Xaml.find(card, "Detail")
        detail.visibility = selected == key ? .visible : .collapsed
        button.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.selected = self.selected == key ? nil : key
                self.draw()
            }
        }
        if let note = entry.task.note, !note.isEmpty {
            let label: TextBlock = Xaml.find(card, "Note")
            label.text = MarkdownPlainText.convert(note, lines: true)
            label.visibility = .visible
        }
        let message: TextBox = Xaml.find(card, "Message")
        let label = "Reply to \(entry.destination)"
        (Xaml.find(card, "Destination") as TextBlock).text = label
        try? AutomationProperties.setName(message, label)
        message.placeholderText = "Write a reply"
        message.text = drafts[key] ?? ""
        message.isEnabled = !sending.contains(key)
        let send: Button = Xaml.find(card, "Send")
        try? AutomationProperties.setName(send, "Send to \(entry.destination)")
        send.isEnabled = message.isEnabled && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        message.textChanged.addHandler { [weak self, send] sender, _ in
            MainActor.assumeIsolated {
                guard let text = (sender as? TextBox)?.text else { return }
                self?.drafts[key] = text
                send.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        send.click.addHandler { [weak self] _, _ in Task { @MainActor in await self?.reply(to: entry) } }
        (Xaml.find(card, "OpenChat") as Button).click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated { entry.open(using: self?.opened) }
        }
        return card
    }

    private func reply(to entry: Entry) async {
        let key = entry.key
        guard let text = drafts[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              sending.insert(key).inserted else { return }
        draw()
        defer { sending.remove(key); draw() }
        do {
            guard currentEntries().contains(where: { $0.key == key }) else { throw LinkError("This task is no longer open.") }
            if DesktopSource.isLocal(entry.chat) {
                _ = try runtime.hub.send(text, id: UUID(), taskID: entry.task.id, in: entry.task.conversationID, for: runtime.owner)
            } else {
                guard let row = hubs.row(entry.chat) else { throw LinkError("This conversation is no longer available.") }
                try await row.chats.send(text, to: row.thread, about: entry.task.id)
            }
            drafts[key] = nil
            opened?(entry.chat, nil)
        } catch {
            await Dialog.tell("Couldn’t send reply", error.localizedDescription, over: root)
        }
    }

    private static let layout = """
    <Grid ColumnSpacing="12">
      <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Button x:Name="Back" AutomationProperties.Name="Back to conversations" ToolTipService.ToolTip="Back to conversations">
        <FontIcon Glyph="&#xE72B;" FontSize="16"/>
      </Button>
      <TextBlock Grid.Column="1" Text="Tasks" Style="{StaticResource TitleTextBlockStyle}"/>
    </Grid>
    <Grid ColumnSpacing="8">
      <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
      <StackPanel Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" CornerRadius="8" Padding="12">
        <TextBlock x:Name="Open" Style="{StaticResource TitleTextBlockStyle}"/>
        <TextBlock Text="All Open" TextWrapping="Wrap"/>
      </StackPanel>
      <StackPanel Grid.Column="1" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" CornerRadius="8" Padding="12">
        <TextBlock x:Name="Mine" Style="{StaticResource TitleTextBlockStyle}" Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}"/>
        <TextBlock Text="Waiting on Me" TextWrapping="Wrap"/>
      </StackPanel>
      <StackPanel Grid.Column="2" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" CornerRadius="8" Padding="12">
        <TextBlock x:Name="Others" Style="{StaticResource TitleTextBlockStyle}"/>
        <TextBlock Text="Waiting on Others" TextWrapping="Wrap"/>
      </StackPanel>
    </Grid>
    <TextBox x:Name="SearchTasks" PlaceholderText="Search tasks, bots and conversations" AutomationProperties.Name="Search tasks"/>
    <Grid ColumnSpacing="12">
      <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
      <ComboBox x:Name="Filter" Header="State" HorizontalAlignment="Stretch"/>
      <ComboBox x:Name="Grouping" Grid.Column="1" Header="Group by" HorizontalAlignment="Stretch"/>
    </Grid>
    <StackPanel x:Name="Rows" Spacing="8"/>
    """

    private static let empty = """
    <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="10" Padding="24,48">
      <FontIcon Glyph="&#xE9D5;" FontSize="32" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
      <TextBlock x:Name="EmptyTitle" Style="{StaticResource SubtitleTextBlockStyle}" TextAlignment="Center" TextWrapping="Wrap"/>
      <TextBlock x:Name="Hint" TextAlignment="Center" TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
    </StackPanel>
    """

    private static let row = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" CornerRadius="8" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <Button x:Name="Task" HorizontalAlignment="Stretch" HorizontalContentAlignment="Stretch" Padding="14,12" Background="Transparent">
        <Grid ColumnSpacing="12">
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <StackPanel Spacing="4">
            <TextBlock x:Name="Title" TextWrapping="Wrap" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            <TextBlock x:Name="Info" TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </StackPanel>
          <TextBlock x:Name="Updated" Grid.Column="1" Style="{StaticResource CaptionTextBlockStyle}" VerticalAlignment="Center"/>
          <FontIcon Grid.Column="2" Glyph="&#xE70D;" FontSize="12"/>
        </Grid>
      </Button>
      <StackPanel x:Name="Detail" Grid.Row="1" Padding="14,10,14,14" Spacing="12">
        <TextBlock x:Name="Note" TextWrapping="Wrap" Visibility="Collapsed" IsTextSelectionEnabled="True"/>
        <TextBlock x:Name="Destination" TextWrapping="Wrap" Style="{StaticResource BodyStrongTextBlockStyle}"/>
        <TextBox x:Name="Message" MinHeight="80" MaxHeight="200" AcceptsReturn="True" TextWrapping="Wrap" AutomationProperties.Name="Task reply"/>
        <Grid ColumnSpacing="8">
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Button x:Name="OpenChat" Content="Open Conversation"/>
          <Button x:Name="Send" Grid.Column="1" Content="Send" Style="{StaticResource AccentButtonStyle}"/>
        </Grid>
      </StackPanel>
    </Grid>
    """
}
