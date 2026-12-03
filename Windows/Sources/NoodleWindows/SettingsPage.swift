import Foundation
import HubClient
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
        case keybindings = "Keybindings"
        case hub = "Hub"
    }

    private let content: StackPanel
    private var page: Page?
    private var isSettingUp = false
    private var isCheckingHarnesses = false
    private let hubs: HubSource
    private let over: UIElement
    private let pickPicture: () async -> URL?
    /// After this PC left its last Hub, to join another.
    var leftEveryHub: (() -> Void)?

    /// Whether a new reply plays the Windows sound for an instant message.
    static var playsReplySound: Bool {
        get { UserDefaults.standard.object(forKey: "PlaysReplySound") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "PlaysReplySound")
            UserDefaults.standard.synchronize()
        }
    }

    init(hubs: HubSource, over: UIElement, pickPicture: @escaping () async -> URL?) {
        self.hubs = hubs
        self.over = over
        self.pickPicture = pickPicture
        root = Xaml.load("""
        <ScrollViewer xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <StackPanel x:Name="Content" Padding="24,16,24,24" Spacing="8" MaxWidth="720" HorizontalAlignment="Left"/>
        </ScrollViewer>
        """) as! ScrollViewer
        content = Xaml.find(root, "Content")
    }

    func show() {
        content.children.clear()
        guard let page else {
            heading("Settings", style: "TitleTextBlockStyle")
            for destination in Page.allCases {
                let row = button(destination.rawValue) { [weak self] in self?.navigate(to: destination) }
                row.horizontalAlignment = .stretch
                row.horizontalContentAlignment = .left
                row.minHeight = 48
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
        case .keybindings: shortcuts()
        case .hub: hubSettings()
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

    private func chat() {
        let sound = ToggleSwitch()
        sound.header = "Play a sound for new replies"
        sound.isOn = Self.playsReplySound
        sound.toggled.addHandler { [weak sound] _, _ in
            if let sound { Self.playsReplySound = sound.isOn }
        }
        content.children.append(sound)
    }

    /// How groups that keep the default notify, on every Hub that knows Mentions Only.
    private func general() {
        let joined = hubs.hubs.chats.filter(\.notifiesMentions)
        guard !joined.isEmpty else {
            line("Group notification defaults are unavailable on your connected Hubs.", secondary: true)
            return
        }
        let box = ComboBox()
        box.header = "Groups notify"
        box.items.append("For All Messages")
        box.items.append("For Mentions Only")
        box.selectedIndex = joined.first?.pairing.status?.groupNotifications == .mentions ? 1 : 0
        box.selectionChanged.addHandler { [weak box] _, _ in
            MainActor.assumeIsolated {
                guard let box else { return }
                let level: LinkNotifications = box.selectedIndex == 1 ? .mentions : .all
                Task { @MainActor in await self.perform { for chats in joined { try await chats.setGroupNotifications(level) } } }
            }
        }
        content.children.append(box)
    }

    private func shortcuts() {
        for shortcut in Shortcuts.offered {
            line("\(shortcut.title): \(Shortcuts.text(shortcut) ?? "None")")
        }
        line("Settings: \(Shortcuts.text(Shortcuts.settings))")
    }

    // MARK: Noodle Server on this PC

    /// The server the app set up here and its Windows startup setting.
    private func thisPC() {
        heading("Noodle Server on This PC")
        let status = Xaml.load("""
        <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Text="Checking…"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        """) as! TextBlock
        content.children.append(status)
        Task { @MainActor in status.text = await LocalServer.isRunning() ? "Running" : "Not running" }
        let signIn = ToggleSwitch()
        signIn.header = "Start when you sign in to Windows"
        signIn.isOn = LocalServer.startsAtSignIn
        signIn.toggled.addHandler { [weak signIn] _, _ in
            if let signIn { LocalServer.setStartsAtSignIn(signIn.isOn) }
        }
        content.children.append(signIn)
        buttons([button("Start") { [self] in await perform { try await LocalServer.ensureRunning() } }])
    }

    private func harnessSettings() {
        if LocalServer.isSetUp { localHarnesses() }
        for chats in hubs.hubs.chats { harnesses(chats) }
    }

    private func localHarnesses() {
        heading("On This PC")
        for harness in LocalServer.harnesses {
            heading(harness.name, style: "BodyStrongTextBlockStyle")
            line(harness.path == nil ? "Installation not found" : "Installed", secondary: true)
        }
        var actions = [button("Installation Guide") {
            if let guide = URL(string: "https://github.com/pdparchitect/noodle/blob/main/Windows/README.md#get-started") {
                Browser.open(guide)
            }
        }]
        if LocalServer.isAppsConfiguration {
            line("Noodle Server restarts if the available harnesses change.", secondary: true)
            let check = button("Check for Harnesses") { [self] in
                guard !isCheckingHarnesses else { return }
                isCheckingHarnesses = true
                show()
                await perform {
                    defer { self.isCheckingHarnesses = false }
                    try await LocalServer.refreshHarnesses()
                }
            }
            check.isEnabled = !isCheckingHarnesses
            actions.append(check)
        }
        buttons(actions)
    }

    // MARK: Hubs

    private func hubSettings() {
        if let local = hubs.hubs.chats.first(where: { LocalServer.owns($0.pairing) }) {
            thisPC()
            hubDetails(local, isLocal: true)
        } else if LocalServer.programs != nil {
            heading("Noodle Server on This PC")
            line("Run bots and harnesses on this PC and invite other devices to connect.", secondary: true)
            let setup = button("Set Up Noodle on This PC") { [weak self] in await self?.setUpThisPC() }
            setup.isEnabled = !isSettingUp
            buttons([setup])
        }

        for chats in hubs.hubs.chats where !LocalServer.owns(chats.pairing) {
            heading(chats.hubName)
            hubDetails(chats, isLocal: false)
        }
        heading("Join Another Hub")
        buttons([button("Join Hub…") { [self] in await join() }])
    }

    private func setUpThisPC() async {
        guard !isSettingUp else { return }
        isSettingUp = true
        show()
        await perform {
            defer { self.isSettingUp = false }
            try await LocalServer.setUp(joining: self.hubs)
        }
    }

    private func hubDetails(_ chats: HubChats, isLocal: Bool) {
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
        if !isLocal {
            actions.append(button("Leave…") { [self] in await leave(chats) })
        }
        buttons(actions)
        if status?.isAdmin == true { people(chats) }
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
        if hubs.hubs.chats.isEmpty { leftEveryHub?() } else { show() }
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

    /// What the Hub lends the person, and how to sign one in: here, on the PC that runs the Hub, or there.
    private func harnesses(_ chats: HubChats) {
        let lent = chats.pairing.status?.harnesses ?? []
        heading(chats.hubName)
        guard !lent.isEmpty else {
            line(chats.isConnected ? "No harnesses available for your plan." : "Hub disconnected.", secondary: true)
            return
        }
        let local = HarnessLogin.isLocal(chats.pairing)
        for harness in lent {
            let login = harness.profileName.map { "\(harness.provider)/\($0)" } ?? harness.provider
            let name = harness.profileName.map { "\(harness.providerName) (\($0))" } ?? harness.providerName
            heading(name, style: "BodyStrongTextBlockStyle")
            line(harness.models.count == 1 ? "1 model" : "\(harness.models.count) models", secondary: true)
            if local, let noodlectl = HarnessLogin.noodlectl {
                buttons([button("Sign In…") { HarnessLogin.run(noodlectl, login: login) }])
            } else {
                line("To sign in, run on the computer your Hub runs on: noodlectl harness login \(login)", secondary: true)
            }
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
