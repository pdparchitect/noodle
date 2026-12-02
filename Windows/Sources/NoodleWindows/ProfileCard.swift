import Foundation
import HubClient
import HubLink
import WindowsFoundation
import WinUI

/// A bot's or group's profile, from its name in the conversation's header: its picture, what it is for, what it is
/// doing and what it runs on, or a group's bots, with what the person can do with it, as on the Mac and phone.
@MainActor final class ProfileCard {
    private let hubs: HubSource
    private let root: UIElement
    private let pickPicture: () async -> URL?
    private let work: WorkViews
    /// Called with a bot or group just made, to open its conversation.
    var opened: ((String) -> Void)?

    init(hubs: HubSource, root: UIElement, work: WorkViews, pickPicture: @escaping () async -> URL?) {
        self.hubs = hubs
        self.root = root
        self.work = work
        self.pickPicture = pickPicture
    }

    // MARK: Making

    func newBot() {
        guard let chats = hubs.chatsForNew else { return }
        Task { @MainActor in
            guard let bot = await BotEditor.run(nil, on: chats, over: root, pickPicture: pickPicture) else { return }
            opened?(HubSource.id(HubList.Row(chats: chats, thread: .bot(bot)).id))
        }
    }

    func newGroup() {
        guard let chats = hubs.chatsForNew else { return }
        Task { @MainActor in
            guard let group = await GroupEditor.run(nil, on: chats, over: root) else { return }
            opened?(HubSource.id(HubList.Row(chats: chats, thread: .group(group)).id))
        }
    }

    // MARK: The card

    func show(_ id: String, at target: FrameworkElement) {
        guard let row = hubs.row(id) else { return }
        let flyout = Flyout()
        flyout.content = card(for: row, closing: flyout)
        try? flyout.showAt(target)
    }

    private func card(for row: HubList.Row, closing flyout: Flyout) -> UIElement {
        let card = Xaml.load(Self.layout) as! Grid
        let chats = row.chats, thread = row.thread
        let picture: Picture = thread.bot.map {
            .bot(id: $0.id, symbol: $0.draft.avatarSymbolName, colour: $0.draft.avatarColorIndex, image: $0.draft.avatarImageData)
        } ?? .group(thread.id)
        (Xaml.find(card, "Picture") as Grid).children.append(BotAvatar.element(picture, name: thread.name, size: 64))
        (Xaml.find(card, "Name") as TextBlock).text = thread.name
        func line(_ name: String, _ text: String?) {
            guard let text, !text.isEmpty else { return }
            let block: TextBlock = Xaml.find(card, name)
            block.text = text
            block.visibility = .visible
        }
        line("About", thread.about)
        let actions: StackPanel = Xaml.find(card, "Actions")
        func action(_ title: String, _ work: @escaping @MainActor () async -> Void) {
            let button = Button()
            button.content = title
            button.horizontalAlignment = .stretch
            button.click.addHandler { _, _ in
                try? flyout.hide()
                Task { @MainActor in await work() }
            }
            actions.children.append(button)
        }
        switch thread {
        case .bot(let bot):
            line("Owner", bot.owner.map { "\($0)'s bot" })
            line("Activity", bot.activity)
            let harness = chats.harnesses(keeping: bot.draft).first { $0.provider == bot.draft.provider && $0.profile == bot.draft.profile }
            let model: String? = harness?.models.first { $0.id == bot.draft.model }?.name ?? bot.draft.model
            var runsOn = bot.draft.provider
            if let harness { runsOn = harness.profileName.map { "\(harness.providerName) (\($0))" } ?? harness.providerName }
            line("Runs", [runsOn, model ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
            // A bot someone shared is only talked with.
            guard bot.owner == nil else { break }
            action("Edit…") { [self] in _ = await BotEditor.run(bot, on: chats, over: root, pickPicture: pickPicture) }
            action("Tools…") { [self] in await work.showBotTools(bot, on: chats) }
            if chats.canShareBots { action("Share…") { [self] in await work.showSharing(bot, on: chats) } }
            if bot.phase == .failed || bot.pause?.kickable == true { action("Kick") { [self] in await kick(bot, on: chats) } }
            action("New Session") { [self] in await newSession(bot, on: chats) }
            if bot.phase == .ready { action("Organize") { [self] in await perform { try await chats.organize(bot) } } }
            if chats.suspendsBots { addSuspend(bot, on: chats, to: actions, closing: flyout) }
            action("Delete Bot") { [self] in await delete(bot, on: chats) }
        case .group(let group):
            line("Members", chats.members(of: group).map { group.draft.leadID == $0.id ? "\($0.draft.name) (lead)" : $0.draft.name }
                .joined(separator: ", "))
            if chats.mutesGroups { addNotifications(group, on: chats, to: card) }
            action("Edit…") { [self] in _ = await GroupEditor.run(group, on: chats, over: root) }
            action("Delete Group") { [self] in await delete(group, on: chats) }
        }
        action("Change Background…") { [self] in
            await work.changeBackground(in: HubSource.id(row.id), current: thread.background?.preset)
        }
        actions.visibility = actions.children.size > 0 ? .visible : .collapsed
        return card
    }

    /// Suspend, with how long, or Unsuspend while it is.
    private func addSuspend(_ bot: LinkBot, on chats: HubChats, to actions: StackPanel, closing flyout: Flyout) {
        let button = Button()
        button.horizontalAlignment = .stretch
        if let until = bot.suspendedUntil, until > Date() {
            button.content = "Unsuspend"
            button.click.addHandler { [self] _, _ in
                try? flyout.hide()
                Task { @MainActor in await perform { try await chats.setSuspended(until: nil, bot) } }
            }
        } else {
            button.content = "Suspend"
            let menu = MenuFlyout()
            for choice in LinkSuspensionChoice.allCases {
                let item = MenuFlyoutItem()
                item.text = choice.title
                item.click.addHandler { [self] _, _ in
                    try? flyout.hide()
                    Task { @MainActor in await perform { try await chats.setSuspended(until: choice.until(), bot) } }
                }
                menu.items.append(item)
            }
            button.flyout = menu
        }
        actions.children.append(button)
    }

    /// How the group notifies, on its own or as all groups do, as on the phone.
    private func addNotifications(_ group: LinkGroup, on chats: HubChats, to card: Grid) {
        let box: ComboBox = Xaml.find(card, "Notifications")
        var levels: [LinkNotifications] = [.default, .all]
        if chats.notifiesMentions { levels.append(.mentions) }
        levels.append(.muted)
        let everyGroup = chats.pairing.status?.groupNotifications ?? .all
        for level in levels {
            switch level {
            case .default: box.items.append(everyGroup == .mentions ? "Default (Mentions Only)" : "Default (All Messages)")
            case .all: box.items.append("All Messages")
            case .mentions: box.items.append("Mentions Only")
            default: box.items.append("Muted")
            }
        }
        box.selectedIndex = Int32(levels.firstIndex(of: chats.chosenNotifications(of: group) ?? .default) ?? 0)
        box.visibility = .visible
        box.selectionChanged.addHandler { [self, weak box] _, _ in
            guard let box, box.selectedIndex >= 0 else { return }
            let level = levels[Int(box.selectedIndex)]
            Task { @MainActor in await perform { try await chats.setNotifications(level, of: group) } }
        }
    }

    // MARK: Acting

    private func kick(_ bot: LinkBot, on chats: HubChats) async {
        await perform {
            guard let confirmation = try await chats.kick(bot) else { return }
            let answer = await Dialog.ask(confirmation.title, confirmation.message, confirm: confirmation.confirmTitle,
                                          other: confirmation.offersNewSession ? "New Session" : nil, over: self.root)
            switch answer {
            case .primary: try await chats.confirmKick(confirmation, for: bot)
            case .secondary: try await chats.startNewSession(bot)
            default: break
            }
        }
    }

    private func newSession(_ bot: LinkBot, on chats: HubChats) async {
        let name = bot.draft.name
        guard await Dialog.ask("Start a new session for \(name)?",
                               "\(name) will start with a fresh context. Its workspace, memory and messages are kept.",
                               confirm: "New Session", over: root) == .primary else { return }
        await perform { try await chats.startNewSession(bot) }
    }

    private func delete(_ bot: LinkBot, on chats: HubChats) async {
        guard await Dialog.ask("Delete \(bot.draft.name)?", "The bot and its conversation are deleted from the Hub for all your devices.",
                               confirm: "Delete", over: root) == .primary else { return }
        await perform { try await chats.delete(bot) }
    }

    private func delete(_ group: LinkGroup, on chats: HubChats) async {
        guard await Dialog.ask("Delete \(group.draft.name)?",
                               "The group and its messages are deleted from the Hub for all your devices. Its bots stay.",
                               confirm: "Delete", over: root) == .primary else { return }
        await perform { try await chats.deleteGroup(group) }
    }

    /// Asks the Hub, saying what went wrong if it did.
    private func perform(_ work: @escaping @MainActor () async throws -> Void) async {
        do { try await work() } catch { await Dialog.tell("That didn't work", error.localizedDescription, over: root) }
    }

    private static let layout = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Width="320" RowSpacing="12">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <StackPanel Orientation="Horizontal" Spacing="12">
        <Grid x:Name="Picture" Width="64" Height="64"/>
        <StackPanel VerticalAlignment="Center" Spacing="2" MaxWidth="230">
          <TextBlock x:Name="Name" Style="{StaticResource SubtitleTextBlockStyle}" TextWrapping="Wrap"/>
          <TextBlock x:Name="Owner" Visibility="Collapsed" Style="{StaticResource CaptionTextBlockStyle}"
                     Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        </StackPanel>
      </StackPanel>
      <StackPanel Grid.Row="1" Spacing="6">
        <TextBlock x:Name="About" Visibility="Collapsed" TextWrapping="Wrap"/>
        <TextBlock x:Name="Activity" Visibility="Collapsed" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        <TextBlock x:Name="Runs" Visibility="Collapsed" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        <TextBlock x:Name="Members" Visibility="Collapsed" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        <ComboBox x:Name="Notifications" Header="Notifications" Visibility="Collapsed" MinWidth="220"/>
      </StackPanel>
      <StackPanel x:Name="Actions" Grid.Row="2" Spacing="6" Visibility="Collapsed"/>
    </Grid>
    """
}
