import Foundation
import HubClient
import HubCore
import HubLink
import NoodleCore
import WindowsFoundation
import WinUI

/// Settings pages in the window beside the conversation sidebar.
@MainActor final class SettingsPage {
    let root: ScrollViewer
    private enum Page: String, CaseIterable {
        case general = "General"
        case conversation = "Conversation"
        case harness = "Harness"
        case bots = "Bots"
        case groups = "Groups"
        case tools = "Tools"
        case keybindings = "Keybindings"
        case permissions = "Permissions"
        case companions = "Companions"
        case hub = "Hub"
        case update = "Update"

        var detail: (icon: String, summary: String) {
            switch self {
            case .general: ("E713", "Conversation order and group notifications")
            case .conversation: ("E8BD", "Message delivery, sessions, sounds and @ names")
            case .harness: ("E756", "Claude Code, Codex and harnesses on your Hubs")
            case .bots: ("E99A", "Open a bot or change its archive status")
            case .groups: ("E902", "Open a group or change its archive status")
            case .tools: ("E90F", "Add tools and manage connections")
            case .keybindings: ("E765", "Keyboard shortcuts")
            case .permissions: ("E72E", "Windows notification permissions")
            case .companions: ("E74C", "Availability of companion apps")
            case .hub: ("E968", "Join and manage Noodle Hubs")
            case .update: ("E895", "Get the latest version of Noodle")
            }
        }
    }

    private let content: StackPanel
    private var page: Page?
    private let hubs: HubSource
    private let over: UIElement
    private let pickPicture: () async -> URL?
    private let source: ChatSource
    private let runtime: LocalRuntime
    private let work: WorkViews
    private var cards: HarnessCards?
    var opened: ((String) -> Void)?
    var orderChanged: (() -> Void)?

    /// Whether a new reply plays the Windows sound for an instant message.
    static var playsReplySound: Bool {
        get { UserDefaults.standard.object(forKey: "PlaysReplySound") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "PlaysReplySound")
            UserDefaults.standard.synchronize()
        }
    }

    init(hubs: HubSource, source: ChatSource, runtime: LocalRuntime, work: WorkViews, over: UIElement, pickPicture: @escaping () async -> URL?) {
        self.source = source
        self.hubs = hubs
        self.runtime = runtime
        self.work = work
        self.over = over
        self.pickPicture = pickPicture
        root = Xaml.page()
        content = Xaml.find(root, "Content")
    }

    func overview() { navigate(to: nil) }

    private func show() {
        cards = nil
        content.children.clear()
        guard let page else {
            heading("Settings", style: "TitleTextBlockStyle")
            for destination in Page.allCases {
                let row = button(destination.rawValue) { [weak self] in self?.navigate(to: destination) }
                let detail = destination.detail
                row.content = Xaml.load("""
                <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" ColumnSpacing="16" Padding="6,4">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <FontIcon Glyph="&#x\(detail.icon);" FontSize="18"/>
                  <StackPanel Grid.Column="1">
                    <TextBlock Text="\(destination.rawValue)"/>
                    <TextBlock Text="\(detail.summary)" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                               Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
                  </StackPanel>
                  <FontIcon Grid.Column="2" Glyph="&#xE76C;" FontSize="12"/>
                </Grid>
                """) as! Grid
                try? AutomationProperties.setName(row, destination.rawValue)
                row.horizontalAlignment = .stretch
                row.horizontalContentAlignment = .stretch
                content.children.append(row)
            }
            return
        }

        buttons([button("Back to Settings") { [weak self] in self?.navigate(to: nil) }])
        heading(page.rawValue, style: "TitleTextBlockStyle")
        switch page {
        case .general: general()
        case .conversation: chat()
        case .harness: harnessSettings()
        case .bots, .groups: conversations(groups: page == .groups)
        case .tools:
            buttons([button("This PC") { [self] in await work.showTools(on: runtime, problem: runtime.toolCredentialProblem) }])
            for chats in hubs.hubs.chats {
                buttons([button(chats.hubName) { [work] in await work.showTools(on: chats) }])
            }
        case .keybindings: shortcuts()
        case .permissions:
            heading("Notifications")
            line("Choose how Windows shows alerts for new replies.")
            buttons([button("Open notification settings") { Browser.openNotificationSettings() }])
        case .companions:
            line("Noodle Applet, Noodle Computer and Noodle Browser are currently available on Mac only.")
        case .update:
            line("To update Noodle for Windows, download the latest ZIP and replace the app folder. Your conversations stay on this PC.")
            buttons([button("Latest release") {
                Browser.open(URL(string: "https://github.com/pdparchitect/noodle/releases/latest")!)
            }])
        case .hub: hubSections()
        }
    }

    private func navigate(to page: Page?) {
        self.page = page
        show()
        _ = try? root.changeView(nil, 0, nil)
        if let first = content.children.getAt(page == nil ? 1 : 0) as? Button {
            _ = try? first.focus(.programmatic)
        }
    }

    // MARK: Pieces

    private func heading(_ text: String, style: String = "SubtitleTextBlockStyle") {
        let block = Xaml.load("""
        <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{StaticResource \(style)}" Margin="0,12,0,0"/>
        """) as! TextBlock
        block.text = text
        content.children.append(block)
    }

    private func line(_ text: String, secondary: Bool = false) {
        let block = Xaml.load("""
        <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TextWrapping="Wrap" IsTextSelectionEnabled="True"\(
            secondary ? #" Foreground="{ThemeResource TextFillColorSecondaryBrush}""# : "")/>
        """) as! TextBlock
        block.text = text
        content.children.append(block)
    }

    private func button(_ title: String, _ action: @escaping @MainActor () async -> Void) -> Button {
        let button = Button()
        button.content = title
        button.click.addHandler { _, _ in MainActor.assumeIsolated { Task { @MainActor in await action() } } }
        return button
    }

    private func buttons(_ list: [Button]) {
        for item in list {
            item.horizontalAlignment = .left
            content.children.append(item)
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) async {
        do { try await work() } catch { await Dialog.tell("That didn't work", error.localizedDescription, over: over) }
        show()
    }

    // MARK: Sections

    private func toggle(_ label: String, value: Bool, save: @escaping @MainActor (Bool) -> Void) {
        let control = ToggleSwitch()
        control.header = label
        control.isOn = value
        control.toggled.addHandler { sender, _ in
            MainActor.assumeIsolated {
                if let control = sender as? ToggleSwitch { save(control.isOn) }
            }
        }
        content.children.append(control)
    }

    private func picker<Value: Equatable>(_ label: String, choices: [Value], current: Value,
                                          name: (Value) -> String, box: ComboBox = ComboBox(),
                                          save: @escaping @MainActor (Value) -> Void) {
        box.header = label
        box.minWidth = 200
        try? AutomationProperties.setName(box, label)
        for choice in choices { box.items.append(name(choice)) }
        box.selectedIndex = Int32(choices.firstIndex(of: current) ?? -1)
        box.selectionChanged.addHandler { sender, _ in
            MainActor.assumeIsolated {
                guard let box = sender as? ComboBox, choices.indices.contains(Int(box.selectedIndex)) else { return }
                save(choices[Int(box.selectedIndex)])
            }
        }
        content.children.append(box)
    }

    private func chat() {
        let defaults = UserDefaults.standard
        heading("Bots on this PC")
        picker("Message delivery", choices: MessageDeliveryMode.allCases, current: MessageDeliveryMode.load(from: defaults),
               name: { $0.displayName }) { mode in
            defaults.set(mode.rawValue, forKey: MessageDeliveryMode.defaultsKey)
            defaults.synchronize()
        }
        line("Automatic queues messages while a bot is busy on Windows. Choose Send immediately to deliver messages during its turn.",
             secondary: true)

        let policy = AgentSessionRollover.load(from: defaults)
        let ages = Set(AgentSessionRollover.ageOptions + [policy.age]).sorted()
        let delays = Set(AgentSessionRollover.idleOptions + [policy.idle]).sorted()
        let idle = ComboBox()
        picker("New session", choices: ages, current: policy.age, name: AgentSessionRollover.ageName) { value in
            defaults.set(value, forKey: AgentSessionRollover.ageDefaultsKey)
            defaults.synchronize()
            idle.isEnabled = value > 0
        }
        picker("When idle for", choices: delays, current: policy.idle, name: AgentSessionRollover.idleName, box: idle) { value in
            defaults.set(value, forKey: AgentSessionRollover.idleDefaultsKey)
            defaults.synchronize()
        }
        idle.isEnabled = policy.isEnabled
        line("An idle bot starts a fresh session once its current session reaches this age. Its workspace, memory and messages stay.",
             secondary: true)
        heading("All conversations")
        toggle("Play a sound for new replies", value: Self.playsReplySound) { Self.playsReplySound = $0 }
        toggle("Show descriptions in the @ name menu", value: MentionCandidate.showDescriptions) {
            MentionCandidate.showDescriptions = $0
        }
        line("Only public descriptions appear beside bot names.", secondary: true)
    }

    private func general() {
        picker("Conversation order", choices: ConversationOrder.allCases, current: DesktopSource.order, name: { $0.name }) {
            [weak self] order in
            UserDefaults.standard.set(order.rawValue, forKey: ConversationOrder.key)
            UserDefaults.standard.synchronize()
            self?.orderChanged?()
        }
        heading("Group notifications")
        picker("In groups, notify me for", choices: [.all, .mentions], current: runtime.everyGroupNotifications,
               name: { $0 == .mentions ? "Only when my name is mentioned" : "All messages" }) { [weak self] value in
            guard let self else { return }
            Task { @MainActor in
                await self.perform {
                    try self.runtime.hub.setGroupNotifications(value, for: self.runtime.owner)
                    var failures: [String] = []
                    for chats in self.hubs.hubs.chats where chats.notifiesMentions && chats.everyGroupNotifications != value {
                        do { try await chats.setGroupNotifications(value) }
                        catch { failures.append("\(chats.hubName): \(error.localizedDescription)") }
                    }
                    if !failures.isEmpty { throw LinkError(failures.joined(separator: "\n")) }
                }
            }
        }
        line("Changing this also updates joined Hubs that support mentions. Direct messages always notify you.", secondary: true)
        groupOverrides()
    }

    /// Keep the owner beside each group. Two Hubs can have groups with the same name or ID.
    private func groupOverrides() {
        heading("Groups with their own notifications")
        var overrides: [(owner: any ProfileActions, group: LinkGroup, place: String, level: LinkNotifications)] = []
        func collect(_ owner: any ProfileActions, place: String) {
            guard owner.mutesGroups else { return }
            for group in owner.groups where group.archivedAt == nil {
                if let level = group.notifications, level != .default {
                    overrides.append((owner, group, place, level))
                }
            }
        }
        collect(runtime, place: "This PC")
        for chats in hubs.hubs.chats { collect(chats, place: chats.hubName) }
        guard !overrides.isEmpty else {
            line("Every group uses the default.", secondary: true)
            return
        }
        let sorted = overrides.sorted { $0.group.draft.name.localizedStandardCompare($1.group.draft.name) == .orderedAscending }
        for item in sorted {
            let choices: [LinkNotifications] = item.owner.notifiesMentions ? [.default, .all, .mentions, .muted] : [.default, .muted]
            picker("\(item.group.draft.name) · \(item.place)", choices: choices, current: item.level, name: { level in
                switch level {
                case .default: item.owner.everyGroupNotifications == .mentions ? "Default (Mentions Only)" : "Default (All Messages)"
                case .all: "All Messages"
                case .mentions: "Mentions Only"
                default: "Muted"
                }
            }) { [weak self] level in
                Task { @MainActor in
                    await self?.perform { try await item.owner.setNotifications(level, of: item.group) }
                }
            }
        }
        buttons([button("Reset All to Default") { [weak self] in
            guard let self, await Dialog.ask("Reset all groups to default?",
                "The groups listed here will use the default on this PC and their respective Hubs.",
                confirm: "Reset", over: self.over) == .primary else { return }
            await self.perform {
                var failures: [String] = []
                for item in sorted {
                    do { try await item.owner.setNotifications(.default, of: item.group) }
                    catch { failures.append("\(item.group.draft.name) (\(item.place)): \(error.localizedDescription)") }
                }
                if !failures.isEmpty { throw LinkError(failures.joined(separator: "\n")) }
            }
        }])
    }

    private func conversations(groups: Bool) {
        let rows = source.sections.filter { ["Bots", "Groups", "Pinned", "Unread"].contains($0.title) }
        let all = rows.flatMap(\.rows) + source.archived
        let matching = all.filter { row in
            if case .group = row.picture { return groups }
            return !groups
        }
        if matching.isEmpty { line(groups ? "No groups yet." : "No bots yet.", secondary: true) }
        for row in matching {
            let location = DesktopSource.isLocal(row.id) ? "This PC" : (hubs.row(row.id)?.chats.hubName ?? "Hub")
            let name = button(row.title + "  /  " + location) { [weak self] in self?.opened?(row.id) }
            name.horizontalAlignment = .stretch
            name.horizontalContentAlignment = .left
            content.children.append(name)
            guard row.isOwned else { continue }
            let archived = ToggleSwitch()
            archived.header = "Archived"
            archived.isOn = row.isArchived
            archived.toggled.addHandler { [weak self] sender, _ in
                MainActor.assumeIsolated {
                    guard let self, let toggle = sender as? ToggleSwitch else { return }
                    let value = toggle.isOn
                    Task { @MainActor in
                        await self.perform {
                            try await self.source.setArchived(value, row.id)
                        }
                    }
                }
            }
            content.children.append(archived)
        }
    }

    private func shortcuts() {
        line("Send: Enter")
        line("New line: Shift+Enter")
        line("Send immediately: Ctrl+Enter")
        line("Complete an @ name: Tab or Enter")
        for shortcut in Shortcuts.offered {
            line("\(shortcut.title): \(Shortcuts.text(shortcut) ?? "None")")
        }
        line("Settings: \(Shortcuts.text(Shortcuts.settings))")
    }

    private func harnessSettings() {
        heading("This PC")
        let cards = HarnessCards(runtime: runtime)
        self.cards = cards
        content.children.append(cards.root)
        Task { @MainActor [runtime] in await runtime.checkHarnesses() }
        for chats in hubs.hubs.chats { harnesses(chats) }
    }

    // MARK: Hubs

    private func hubSections() {
        heading("This PC")
        line("Bots here run while Noodle is open. Hosting other devices from this app is currently available on Mac only.", secondary: true)
        for chats in hubs.hubs.chats {
            heading(chats.hubName)
            let status = chats.pairing.status
            line([chats.isConnected ? "Connected" : "Not connected", status.map { "as \($0.userName) on the \($0.planName) plan" }]
                .compactMap { $0 }.joined(separator: " "), secondary: true)
            var actions = [button("Your Picture…") { [self] in await choosePicture(on: chats) }]
            if chats.pairing.avatar?.image != nil || chats.pairing.avatar?.imageDigest != nil {
                actions.append(button("Remove Picture") { [self] in await perform { try await chats.pairing.setAvatar(nil) } })
            }
            if status?.canPairDevices == true {
                actions.append(button("Pair Another Device…") { [self] in await pair(on: chats) })
            }
            actions.append(button("Leave…") { [self] in await leave(chats) })
            buttons(actions)
            if status?.isAdmin == true { people(chats) }
        }
        heading(hubs.hasHubs ? "Join Another Hub" : "Noodle Hubs")
        buttons([button("Join Hub…") { [self] in await join() }])
    }

    private func choosePicture(on chats: HubChats) async {
        guard let url = await pickPicture() else { return }
        guard let data = try? Data(contentsOf: url), data.count <= BotEditor.pictureLimit else {
            return await Dialog.tell("Choose a smaller picture", "Choose a picture under 1 MB.", over: over)
        }
        await perform { try await chats.pairing.setAvatar(LinkAvatar(image: data)) }
    }

    /// A one-time link that pairs another of the person's devices.
    private func pair(on chats: HubChats) async {
        let invitation: LinkInvitation
        do { invitation = try await chats.pairing.invite() } catch {
            return await Dialog.tell("That didn't work", error.localizedDescription, over: over)
        }
        await showLink(invitation, title: "Pair Another Device",
                       message: "Open this link on the other device within 15 minutes, or paste it into Noodle there.")
    }

    private func showLink(_ invitation: LinkInvitation, title: String, message: String) async {
        let link = invitation.url().absoluteString
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="\(MessageText.escaped(title))"
                       PrimaryButtonText="Copy Link" CloseButtonText="Done" DefaultButton="Primary">
          <StackPanel Spacing="10" MaxWidth="420">
            <TextBlock TextWrapping="Wrap" Text="\(MessageText.escaped(message))"/>
            <TextBox x:Name="Link" IsReadOnly="True" TextWrapping="Wrap"/>
          </StackPanel>
        </ContentDialog>
        """, over: over)
        (Xaml.find(dialog, "Link") as TextBox).text = link
        if await Dialog.show(dialog) == .primary { Clipboard.copy(link) }
    }

    private func leave(_ chats: HubChats) async {
        guard await Dialog.ask("Leave \(chats.hubName)?", "This PC stops showing its bots and forgets its key; the Hub forgets this PC.",
                               confirm: "Leave", over: over) == .primary else { return }
        hubs.hubs.leave(chats)
        show()
    }

    private func join() async {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Join Hub"
                       PrimaryButtonText="Join" CloseButtonText="Cancel" DefaultButton="Primary">
          <StackPanel Spacing="10" MinWidth="380">
            <TextBox x:Name="Invitation" PlaceholderText="Invitation link" TextWrapping="Wrap"/>
            <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed" Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
          </StackPanel>
        </ContentDialog>
        """, over: over)
        let invitation: TextBox = Xaml.find(dialog, "Invitation"), problem: TextBlock = Xaml.find(dialog, "Problem")
        while await Dialog.show(dialog) == .primary {
            guard let error = await hubs.join(invitation.text) else { return show() }
            problem.text = error
            problem.visibility = .visible
        }
    }

    // MARK: Harnesses

    /// What the Hub lends the person, and how to sign one in on the computer that runs it.
    private func harnesses(_ chats: HubChats) {
        let lent = chats.pairing.status?.harnesses ?? []
        heading(chats.hubName)
        guard !lent.isEmpty else {
            line(chats.isConnected ? "No harnesses available for your plan." : "Hub disconnected.", secondary: true)
            return
        }
        for harness in lent {
            let login = harness.profileName.map { "\(harness.provider)/\($0)" } ?? harness.provider
            let name = harness.profileName.map { "\(harness.providerName) (\($0))" } ?? harness.providerName
            heading(name, style: "BodyStrongTextBlockStyle")
            line(harness.models.count == 1 ? "1 model" : "\(harness.models.count) models", secondary: true)
            line("To sign in, run on the computer your Hub runs on: noodlectl harness login \(login)", secondary: true)
        }
    }

    // MARK: People

    /// For an admin: the Hub's people, inviting one's device, adding and removing people.
    private func people(_ chats: HubChats) {
        heading("People", style: "BodyStrongTextBlockStyle")
        let users = HubUsers(pairing: chats.pairing)
        let list = StackPanel()
        list.spacing = 6
        content.children.append(list)
        buttons([button("Add Person…") { [self] in await add(to: users) }])
        Task { @MainActor in
            await users.load()
            if let error = users.error { list.children.append(Self.text(error)) }
            for user in users.users {
                let row = StackPanel()
                row.orientation = .horizontal
                row.spacing = 8
                let tags = LinkUserTag.tags(isAdmin: user.isAdmin, isSuspended: user.isSuspended).map(\.title)
                let words = ([user.name, users.planName(of: user)].compactMap { $0 } + tags).joined(separator: " · ")
                row.children.append(Self.text(words))
                row.children.append(button("Invite…") { [self] in
                    guard let invitation = await users.invite(user) else {
                        return await Dialog.tell("That didn't work", users.error ?? "The Hub made no invitation.", over: over)
                    }
                    await showLink(invitation, title: "Invite \(user.name)",
                                   message: "Send \(user.name) this link. It pairs one device and works for 15 minutes.")
                })
                if !user.isAdmin {
                    row.children.append(button("Remove") { [self] in
                        guard await Dialog.ask("Remove \(user.name)?", "Their bots, devices and conversations are removed from the Hub.",
                                               confirm: "Remove", over: over) == .primary else { return }
                        await users.remove(user)
                        show()
                    })
                }
                list.children.append(row)
            }
        }
    }

    private static func text(_ words: String) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.verticalAlignment = .center
        return block
    }

    private func add(to users: HubUsers) async {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Add Person"
                       PrimaryButtonText="Add" CloseButtonText="Cancel" DefaultButton="Primary">
          <TextBox x:Name="Name" Header="Name" MinWidth="320"/>
        </ContentDialog>
        """, over: over)
        let name: TextBox = Xaml.find(dialog, "Name")
        guard await Dialog.show(dialog) == .primary else { return }
        let typed = name.text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return }
        if await users.add(named: typed) == nil, let error = users.error { await Dialog.tell("That didn't work", error, over: over) }
        show()
    }
}
