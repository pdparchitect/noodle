// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleRuntime
import ProductIdentity
import WindowsFoundation
import WinUI

/// A bot's or group's profile, from its name in the conversation's header: its picture, what it is for, what it is
/// doing and what it runs on, or a group's bots, with what the person can do with it, as on the Mac and phone.
@MainActor final class ProfileCard {
    /// A bot or group the card shows, with what can be done with it and the conversation it is in.
    struct Subject {
        let actions: any ProfileActions
        let thread: HubThread
        let chat: String
    }

    private let root: UIElement
    private let pickPicture: () async -> URL?
    /// Tool, sharing and background dialogs for this window.
    private let work: WorkViews?
    private let find: (String) -> Subject?
    /// Exports a bot or group of this PC, by its ID, to move it to another machine.
    var export: ((Foundation.UUID) -> Void)?
    /// Usage: shows what a bot of this PC used, by its ID.
    var usage: ((Foundation.UUID) -> Void)?
    /// Message: opens a conversation, by its sidebar ID, from a profile shown elsewhere.
    var openChat: ((String) -> Void)?
    var openGroup: ((String) -> Void)?
    var localDate: ((Foundation.UUID) -> Date?)?
    /// Reply: addresses a group's member, by name, in the group on screen.
    var reply: ((String) -> Void)?

    init(hubs: HubSource, root: UIElement, work: WorkViews, pickPicture: @escaping () async -> URL?) {
        self.root = root
        self.work = work
        self.pickPicture = pickPicture
        find = { [weak hubs] id in
            hubs?.row(id).map { Subject(actions: $0.chats, thread: $0.thread, chat: HubSource.id($0.id)) }
        }
    }

    /// This PC's bots and groups, run in the app.
    init(runtime: LocalRuntime, root: UIElement, work: WorkViews, pickPicture: @escaping () async -> URL?) {
        self.work = work
        self.root = root
        self.pickPicture = pickPicture
        find = { [weak runtime] id in
            guard let runtime, let conversation = UUID(uuidString: id) else { return nil }
            if let bot = runtime.bots.first(where: { $0.conversationID == conversation }) {
                return Subject(actions: runtime, thread: .bot(bot), chat: id)
            }
            return runtime.groups.first { $0.id == conversation }.map { Subject(actions: runtime, thread: .group($0), chat: id) }
        }
    }

    // MARK: The card

    /// `from` is the conversation on screen, which a bot of a group shown from it can be replied to in, and which other
    /// conversations can be opened from with Message, as on the Mac.
    func show(_ id: String, at target: FrameworkElement, from: String? = nil) {
        guard let subject = find(id) else { return }
        let flyout = Flyout()
        flyout.content = card(for: subject, closing: flyout, from: from ?? id)
        try? flyout.showAt(target)
    }

    private func card(for subject: Subject, closing flyout: Flyout, from: String) -> UIElement {
        let card = Xaml.load(Self.layout) as! Grid
        let chats = subject.actions, thread = subject.thread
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
        if thread.isArchived {
            // Nothing else applies until it is brought back, as on the Mac.
            line("Subtitle", "Archived")
            if thread.bot?.owner == nil {
                action("Unarchive") { [self] in await perform { try await chats.setArchived(false, thread) } }
                switch thread {
                case .bot(let bot): action("Delete Bot") { [self] in await delete(bot, on: chats) }
                case .group(let group): action("Delete Group") { [self] in await delete(group, on: chats) }
                }
            }
            actions.visibility = actions.children.size > 0 ? .visible : .collapsed
            return card
        }
        // Reply and Message first, as the Mac's profile lists them.
        if let reply, let bot = thread.bot, from != subject.chat, find(from)?.thread.group?.draft.botIDs.contains(bot.id) == true {
            action("Reply") { reply(bot.draft.name) }
        }
        if let openChat, from != subject.chat { action("Message") { openChat(subject.chat) } }
        switch thread {
        case .bot(let bot):
            line("Subtitle", bot.owner.map { "\($0)'s bot" })
            line("Activity", bot.activity)
            let harness = chats.harnesses(keeping: bot.draft).first { $0.provider == bot.draft.provider && $0.profile == bot.draft.profile }
            let model: String? = harness?.models.first { $0.id == bot.draft.model }?.name ?? bot.draft.model
            var runsOn = bot.draft.provider
            if let harness { runsOn = harness.profileName.map { "\(harness.providerName) (\($0))" } ?? harness.providerName }
            line("Runs", [runsOn, model ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
            addGroups(of: bot, in: subject, to: actions, closing: flyout)
            // A bot someone shared is only talked with.
            guard bot.owner == nil else { break }
            action("Edit…") { [self] in _ = await BotEditor.run(bot, in: [CreationPlace(name: chats.keptOn, chats: chats)], over: root, pickPicture: pickPicture) }
            if let activity = chats.activity(of: bot) {
                action("Activity") { ActivityWindow.show(subject.chat, name: bot.draft.name, source: activity) }
            }
            if let usage { action("Usage") { usage(bot.id) } }
            if let work, let hub = chats as? HubChats, hub.canShareBots {
                action("Share…") { await work.showSharing(bot, on: hub) }
            }
            if bot.phase == .failed || bot.pause?.kickable == true { action("Kick") { [self] in await kick(bot, on: chats) } }
            action("New Session") { [self] in await newSession(bot, on: chats) }
            if bot.phase == .ready { action("Organize") { [self] in await perform { try await chats.organize(bot) } } }
            if chats.suspendsBots { addSuspend(bot, on: chats, to: actions, closing: flyout) }
            if let export { action("Export…") { export(bot.id) } }
            action("Delete Bot") { [self] in await delete(bot, on: chats) }
        case .group(let group):
            line("Members", chats.members(of: group).map { group.draft.leadID == $0.id ? "\($0.draft.name) (lead)" : $0.draft.name }
                .joined(separator: ", "))
            if group.archivedAt == nil, let date = group.archiveAt {
                line("Subtitle", GroupArchiveChoice.detail(date))
            }
            if chats.mutesGroups { addNotifications(group, on: chats, to: card) }
            action("Edit…") { [self] in _ = await GroupEditor.run(group, in: [CreationPlace(name: chats.keptOn, chats: chats)], over: root, pickPicture: pickPicture) }
            if let export { action("Export…") { export(group.id) } }
            action("Delete Group") { [self] in await delete(group, on: chats) }
        }
        if let work {
            action("Change Background…") { [pickPicture] in await work.changeBackground(for: subject, pickPicture: pickPicture) }
        }
        actions.visibility = actions.children.size > 0 ? .visible : .collapsed
        return card
    }

    struct Membership {
        let id: Foundation.UUID
        let chat: String
        let title: String
        let date: Date
    }

    static func memberships(of bot: Foundation.UUID, in groups: [LinkGroup],
                            destination: (LinkGroup) -> (String, Date)?) -> [Membership] {
        var targets: [Foundation.UUID: (String, Date)] = [:]
        for group in groups where group.draft.keptAs == nil && group.draft.botIDs.contains(bot) {
            targets[group.id] = destination(group)
        }
        let visible = groups.filter { targets[$0.id] != nil }
        return ProfileGroups.list(for: bot, in: visible, members: \.draft.botIDs, archivedAt: \.archivedAt,
                              lastMessageDate: { targets[$0.id]?.1 ?? $0.createdAt }).compactMap { group in
            guard let (chat, date) = targets[group.id] else { return nil }
            return Membership(id: group.id, chat: chat, title: HubThread.group(group).name, date: date)
        }
    }

    private func groups(of bot: Foundation.UUID, on subject: Subject) -> [Membership] {
        Self.memberships(of: bot, in: subject.actions.groups) { group in
            if let hub = subject.actions as? HubChats {
                let thread = HubThread.group(group)
                return (HubSource.id(HubList.Row(chats: hub, thread: thread).id), hub.recency(of: thread))
            }
            guard let date = localDate?(group.id) else { return nil }
            return (group.id.uuidString, date)
        }
    }

    private func addGroups(of bot: LinkBot, in subject: Subject, to actions: StackPanel, closing flyout: Flyout) {
        let groups = groups(of: bot.id, on: subject)
        guard !groups.isEmpty, let openGroup else { return }
        let title = "Groups (\(groups.count))"
        let rows = StackPanel()
        rows.spacing = 2
        for group in groups {
            let row = Button()
            row.horizontalAlignment = .stretch
            row.horizontalContentAlignment = .stretch
            let content = Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                  xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="8">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <Grid x:Name="Avatar" Width="28" Height="28"/>
              <TextBlock Grid.Column="1" x:Name="Label" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
              <TextBlock Grid.Column="2" x:Name="Date" Style="{StaticResource CaptionTextBlockStyle}"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}" VerticalAlignment="Center"/>
            </Grid>
            """) as! Grid
            (Xaml.find(content, "Avatar") as Grid).children.append(BotAvatar.element(.group(group.id), name: group.title, size: 28))
            (Xaml.find(content, "Label") as TextBlock).text = group.title
            (Xaml.find(content, "Date") as TextBlock).text = SidebarTimestamp.text(for: group.date)
            row.content = content
            try? AutomationProperties.setName(row, group.title)
            let original = subject.chat, botID = bot.id
            row.click.addHandler { [weak self] _, _ in
                try? flyout.hide()
                Task { @MainActor in
                    guard let self, let current = self.find(original), current.thread.bot?.id == botID,
                          self.groups(of: botID, on: current).contains(where: { $0.chat == group.chat && $0.id == group.id }) else { return }
                    openGroup(group.chat)
                }
            }
            rows.children.append(row)
        }
        if ProfileGroups.showsInline(count: groups.count) {
            let label = TextBlock()
            label.text = title
            actions.children.append(label)
            actions.children.append(rows)
        } else {
            let button = Button()
            button.content = title
            button.horizontalAlignment = .stretch
            let list = Flyout()
            let scroll = ScrollViewer()
            scroll.width = 320
            scroll.maxHeight = 400
            scroll.content = rows
            list.content = scroll
            button.flyout = list
            actions.children.append(button)
        }
    }

    /// Suspend, with how long, or Unsuspend while it is.
    private func addSuspend(_ bot: LinkBot, on chats: any ProfileActions, to actions: StackPanel, closing flyout: Flyout) {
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
    private func addNotifications(_ group: LinkGroup, on chats: any ProfileActions, to card: Grid) {
        // Made here rather than found in the card's markup, whose selection changes do not always arrive.
        let box = ComboBox()
        box.header = "Notifications"
        box.minWidth = 220
        try? AutomationProperties.setName(box, "Notifications")
        (Xaml.find(card, "NotificationsHost") as StackPanel).children.append(box)
        let choices = notificationChoices(on: chats)
        let levels = choices.map { $0.0 }
        for (_, title) in choices { box.items.append(title) }
        box.selectedIndex = Int32(levels.firstIndex(of: chats.chosenNotifications(of: group) ?? .default) ?? 0)
        // The box held strongly: a weak reference to its Swift wrapper is gone once this function returns, though the
        // control lives on in the card.
        box.selectionChanged.addHandler { [self, box] _, _ in
            MainActor.assumeIsolated {
                guard box.selectedIndex >= 0 else { return }
                let level = levels[Int(box.selectedIndex)]
                Self.log.notice("Setting how a group notifies: \(level.rawValue, privacy: .public)")
                Task { @MainActor in await perform { try await chats.setNotifications(level, of: group) } }
            }
        }
    }

    private func notificationChoices(on chats: any ProfileActions) -> [(LinkNotifications, String)] {
        let fallback = chats.everyGroupNotifications == .mentions ? "Mentions Only" : "All Messages"
        var choices: [(LinkNotifications, String)] = [(.default, "Default (\(fallback))"), (.all, "All Messages")]
        if chats.notifiesMentions { choices.append((.mentions, "Mentions Only")) }
        choices.append((.muted, "Muted"))
        return choices
    }

    /// A context action belongs to the clicked row, even when the composer is in another conversation.
    func addActions(for id: String, to menu: MenuFlyout) {
        guard let subject = find(id), !subject.thread.isArchived else { return }
        let chats = subject.actions
        func add(_ title: String, to submenu: MenuFlyoutSubItem? = nil, checked: Bool = false,
                 _ action: @escaping @MainActor () async throws -> Void) {
            let item = MenuFlyoutItem()
            item.text = title
            if checked {
                item.icon = Xaml.load(#"<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE73E;"/>"#) as? IconElement
            }
            item.click.addHandler { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.find(id) != nil else { return }
                    await self.perform(action)
                }
            }
            if let submenu { submenu.items.append(item) } else { menu.items.append(item) }
        }
        if let group = subject.thread.group, chats.mutesGroups {
            let current = chats.chosenNotifications(of: group) ?? .default
            let notifications = MenuFlyoutSubItem()
            notifications.text = "Notifications"
            for (level, name) in notificationChoices(on: chats) {
                add(name, to: notifications, checked: level == current) { try await chats.setNotifications(level, of: group) }
            }
            menu.items.append(notifications)
        }
        menu.items.append(MenuFlyoutSeparator())
        if let group = subject.thread.group {
            add("Edit Group…") { [root, pickPicture] in _ = await GroupEditor.run(group, in: [CreationPlace(name: chats.keptOn, chats: chats)], over: root, pickPicture: pickPicture) }
        } else if let bot = subject.thread.bot, bot.owner == nil {
            add("Edit Bot…") { [root, pickPicture] in _ = await BotEditor.run(bot, in: [CreationPlace(name: chats.keptOn, chats: chats)], over: root, pickPicture: pickPicture) }
        }
        if let work { add("Change Background…") { [pickPicture] in await work.changeBackground(for: subject, pickPicture: pickPicture) } }
        if let group = subject.thread.group, chats.suspendsBots {
            // As the Mac's: not the bots someone else shares with this person.
            let bots = chats.members(of: group).filter { $0.owner == nil }
            func suspend(until: Date?) async throws {
                var failure: (any Swift.Error)?
                for bot in GroupSuspension.changed(bots, until: until) {
                    do { try await chats.setSuspended(until: until, bot) } catch { failure = failure ?? error }
                }
                if let failure { throw failure }
            }
            if GroupSuspension.isComplete(bots) {
                menu.items.append(MenuFlyoutSeparator())
                add("Unsuspend All Bots in Group") { try await suspend(until: nil) }
            } else if bots.contains(where: { $0.archivedAt == nil }) {
                menu.items.append(MenuFlyoutSeparator())
                let choices = MenuFlyoutSubItem()
                choices.text = "Suspend All Bots in Group"
                let note = MenuFlyoutItem()
                note.text = "Each bot also pauses in its direct chat and other groups"
                note.isEnabled = false
                choices.items.append(note)
                choices.items.append(MenuFlyoutSeparator())
                for choice in LinkSuspensionChoice.allCases {
                    add(choice.title, to: choices) { try await suspend(until: choice.until()) }
                }
                menu.items.append(choices)
            }
        }
        guard let bot = subject.thread.bot, bot.owner == nil else { return }
        if let activity = chats.activity(of: bot) {
            add("Show Activity") { ActivityWindow.show(subject.chat, name: bot.draft.name, source: activity) }
        }
        if let usage { add("Show Usage") { usage(bot.id) } }
        menu.items.append(MenuFlyoutSeparator())
        if bot.phase == .ready { add("Organize") { try await chats.organize(bot) } }
        if bot.phase == .failed || bot.pause?.kickable == true { add("Kick") { [weak self] in await self?.kick(bot, on: chats) } }
        add("New Session") { [weak self] in await self?.newSession(bot, on: chats) }
        if chats.suspendsBots {
            if let until = bot.suspendedUntil, until > Date() {
                add("Unsuspend Bot") { try await chats.setSuspended(until: nil, bot) }
            } else {
                let suspend = MenuFlyoutSubItem()
                suspend.text = "Suspend Bot"
                for choice in LinkSuspensionChoice.allCases {
                    add(choice.title, to: suspend) { try await chats.setSuspended(until: choice.until(), bot) }
                }
                menu.items.append(suspend)
            }
        }
    }

    /// What the command palette offers for the conversation `id`, as the Mac's: edit it and change its background, then
    /// delete it, which asks first.
    func commands(for id: String) -> (edit: [PaletteItem], delete: PaletteItem?) {
        guard let subject = find(id), !subject.thread.isArchived else { return ([], nil) }
        let chats = subject.actions, name = subject.thread.name
        var edit: [PaletteItem] = [], delete: PaletteItem?
        switch subject.thread {
        case .group(let group):
            edit.append(.command("Edit Group…", glyph: "\u{E70F}", on: name) { [self] in
                Task { @MainActor in _ = await GroupEditor.run(group, in: [CreationPlace(name: chats.keptOn, chats: chats)], over: root, pickPicture: pickPicture) }
            })
            delete = .command("Delete Group", glyph: "\u{E74D}", on: name) { [self] in Task { @MainActor in await self.delete(group, on: chats) } }
        case .bot(let bot):
            guard bot.owner == nil else { break }
            edit.append(.command("Edit Bot…", glyph: "\u{E70F}", on: name) { [self] in
                Task { @MainActor in _ = await BotEditor.run(bot, in: [CreationPlace(name: chats.keptOn, chats: chats)], over: root, pickPicture: pickPicture) }
            })
            delete = .command("Delete Bot", glyph: "\u{E74D}", on: name) { [self] in Task { @MainActor in await self.delete(bot, on: chats) } }
        }
        if let work {
            edit.append(.command("Change Background…", glyph: "\u{E91B}", on: name) { [pickPicture] in
                Task { @MainActor in await work.changeBackground(for: subject, pickPicture: pickPicture) }
            })
        }
        if let bot = subject.thread.bot, let activity = chats.activity(of: bot) {
            edit.append(.command("Show Activity", glyph: "\u{EA37}", on: name) {
                ActivityWindow.show(subject.chat, name: bot.draft.name, source: activity)
            })
        }
        return (edit, delete)
    }

    /// The name of the bot of the conversation `id`, while its activity can be shown.
    func activityName(of id: String) -> String? {
        guard let subject = find(id), let bot = subject.thread.bot, subject.actions.activity(of: bot) != nil else { return nil }
        return bot.draft.name
    }

    // MARK: Acting

    /// Kick from a conversation's pause bar: the bot of the conversation `id`, or the member of its group, that waits.
    func kick(_ botID: UUID, in id: String) async {
        guard let subject = find(id) else { return }
        let bots = subject.thread.bot.map { [$0] } ?? subject.thread.group.map { subject.actions.members(of: $0) } ?? []
        guard let bot = bots.first(where: { $0.id == botID }) else { return }
        await kick(bot, on: subject.actions)
    }

    private func kick(_ bot: LinkBot, on chats: any ProfileActions) async {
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

    private func newSession(_ bot: LinkBot, on chats: any ProfileActions) async {
        let name = bot.draft.name
        guard await Dialog.ask("Start a new session for \(name)?",
                               "\(name) will start with a fresh context. Its workspace, memory and messages are kept.",
                               confirm: "New Session", over: root) == .primary else { return }
        await perform { try await chats.startNewSession(bot) }
    }

    private func delete(_ bot: LinkBot, on chats: any ProfileActions) async {
        guard await Dialog.ask("Delete \(bot.draft.name)?", "The bot and its conversation are deleted from \(chats.keptOn).",
                               confirm: "Delete", over: root) == .primary else { return }
        await perform { try await chats.delete(bot) }
    }

    private func delete(_ group: LinkGroup, on chats: any ProfileActions) async {
        guard await Dialog.ask("Delete \(group.draft.name)?",
                               "The group and its messages are deleted from \(chats.keptOn). Its bots stay.",
                               confirm: "Delete", over: root) == .primary else { return }
        await perform { try await chats.deleteGroup(group) }
    }

    /// Asks the Hub, saying what went wrong if it did.
    private func perform(_ work: @escaping @MainActor () async throws -> Void) async {
        do {
            try await work()
        } catch {
            Self.log.error("A profile action failed: \(error.localizedDescription, privacy: .public)")
            await Dialog.tell("That didn't work", error.localizedDescription, over: root)
        }
    }

    private static let log = ProductLog(.app, .lifecycle)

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
          <TextBlock x:Name="Subtitle" Visibility="Collapsed" Style="{StaticResource CaptionTextBlockStyle}"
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
        <StackPanel x:Name="NotificationsHost"/>
      </StackPanel>
      <StackPanel x:Name="Actions" Grid.Row="2" Spacing="6" Visibility="Collapsed"/>
    </Grid>
    """
}

/// What the profile card does with a bot or group, on a joined Hub or on this PC.
@MainActor protocol ProfileActions: ConversationEditing {
    /// Where a deleted bot or group is deleted from, in words.
    var keptOn: String { get }
    var suspendsBots: Bool { get }
    var mutesGroups: Bool { get }
    var notifiesMentions: Bool { get }
    /// How groups notify that were not set on their own.
    var everyGroupNotifications: LinkNotifications { get }
    /// What one of the person's own bots has been doing; nil where it cannot be shown.
    func activity(of bot: LinkBot) -> ActivityWindow.Source?
    func members(of group: LinkGroup) -> [LinkBot]
    func chosenNotifications(of group: LinkGroup) -> LinkNotifications?
    func setNotifications(_ level: LinkNotifications, of group: LinkGroup) async throws
    func setSuspended(until: Date?, _ bot: LinkBot) async throws
    func kick(_ bot: LinkBot) async throws -> LinkKickConfirmation?
    func confirmKick(_ confirmation: LinkKickConfirmation, for bot: LinkBot) async throws
    func startNewSession(_ bot: LinkBot) async throws
    func organize(_ bot: LinkBot) async throws
    func setArchived(_ archived: Bool, _ thread: HubThread) async throws
    func delete(_ bot: LinkBot) async throws
    func deleteGroup(_ group: LinkGroup) async throws
}

extension HubChats: ProfileActions {
    var keptOn: String { "the Hub for all your devices" }
    var everyGroupNotifications: LinkNotifications { pairing.status?.groupNotifications ?? .all }

    func activity(of bot: LinkBot) -> ActivityWindow.Source? {
        guard bot.showsActivity(on: pairing.status) else { return nil }
        return .init(log: ActivityLog(), follow: { [pairing] log in
            await pairing.followActivity(of: bot.id) { frame in
                log.show(activityTitle: frame.activityTitle, modelID: frame.modelID, fallbackLogin: frame.fallbackLogin)
                for line in frame.lines { log.show(id: line.id, date: line.date, title: line.title, detail: line.detail) }
            }
        })
    }
}
