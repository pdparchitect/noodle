// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubCore
import HubLink
import NoodleBrand
import NoodleCore
import NoodletFormat
import Observation
import WindowsFoundation
import WinUI

/// Settings pages in the window beside the conversation sidebar.
@MainActor final class SettingsPage {
    /// The page, scrolling, over a bar pinned to its bottom while a page has one, as Harness's Check Again.
    let root: Grid
    private let scroller: ScrollViewer
    private let footer: Grid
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
            case .general: ("E713", "Bot names, group notifications and power")
            case .conversation: ("E8BD", "Message delivery, sessions, sounds and @ names")
            case .harness: ("E756", "Install, update and sign in to harnesses")
            case .bots: ("E99A", "Wake idle bots, open a bot or change its archive status")
            case .groups: ("E902", "Open a group or change its archive status")
            case .tools: ("E90F", "Add tools and manage connections")
            case .keybindings: ("E765", "Keyboard shortcuts")
            case .permissions: ("E72E", "Notifications and shared noodlet permissions")
            case .companions: ("E74C", "Applet, Computer, Browser and Mobile")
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
    var forgetDrafts: ((URL) throws -> Void)?
    var opened: ((String) -> Void)?
    private var backButton: Button?
    private var desktopHub: DesktopHubSection?
    /// Counts the pages shown, so what one page keeps up to date stops once another shows.
    private var shown = 0
    /// Why a key could not be a shortcut, under the shortcut, until it changes.
    private var shortcutProblems: [NoodleShortcut: String] = [:]

    init(hubs: HubSource, source: ChatSource, runtime: LocalRuntime, work: WorkViews, over: UIElement, pickPicture: @escaping () async -> URL?) {
        self.source = source
        self.hubs = hubs
        self.runtime = runtime
        self.work = work
        self.over = over
        self.pickPicture = pickPicture
        scroller = Xaml.page()
        content = Xaml.find(scroller, "Content")
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <Grid x:Name="Footer" Grid.Row="1" Visibility="Collapsed" Padding="24,12" BorderThickness="0,1,0,0"
                BorderBrush="{ThemeResource DividerStrokeColorDefaultBrush}">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*" MaxWidth="880"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          </Grid>
        </Grid>
        """) as! Grid
        footer = Xaml.find(root, "Footer")
        root.children.append(scroller)
        root.unloaded.addHandler { _, _ in MainActor.assumeIsolated { Shortcuts.isRecording = false } }
    }

    func overview() { navigate(to: nil) }

    private func show() {
        shown += 1
        // A shortcut waited for on the page before stops waiting, so the shortcuts are never left off.
        Shortcuts.isRecording = false
        backButton = nil
        desktopHub = nil
        cards = nil
        content.children.clear()
        footer.children.clear()
        footer.visibility = .collapsed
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
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <FontIcon Glyph="&#x\(detail.icon);" FontSize="18"/>
                  <StackPanel Grid.Column="1">
                    <TextBlock Text="\(destination.rawValue)"/>
                    <TextBlock Text="\(detail.summary)" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                               Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
                  </StackPanel>
                  <FontIcon Grid.Column="3" Glyph="&#xE76C;" FontSize="12"/>
                </Grid>
                """) as! Grid
                try? AutomationProperties.setName(row, destination.rawValue)
                if [.harness, .tools].contains(destination) { followBadge(of: destination, on: row, pageShown: shown) }
                row.horizontalAlignment = .stretch
                row.horizontalContentAlignment = .stretch
                content.children.append(row)
            }
            // Checked on opening Settings, so the pages are badged before one opens, as the Mac's tabs are.
            Task { @MainActor [runtime] in await runtime.checkHarnesses() }
            return
        }

        let header = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="12" Margin="0,8,0,12">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Button x:Name="Back" Style="{StaticResource SubtleButtonStyle}" AutomationProperties.Name="Back to Settings"
                  ToolTipService.ToolTip="Back to Settings" Width="36" Height="36" Padding="0">
            <FontIcon Glyph="&#xE72B;" FontSize="16"/>
          </Button>
          <TextBlock Text="\(page.rawValue)" Grid.Column="1" Style="{StaticResource TitleTextBlockStyle}" TextTrimming="CharacterEllipsis"/>
        </Grid>
        """) as! Grid
        let back: Button = Xaml.find(header, "Back")
        backButton = back
        back.click.addHandler { [weak self] _, _ in Task { @MainActor in self?.overview() } }
        content.children.append(header)
        switch page {
        case .general: general()
        case .conversation: chat()
        case .harness: harnessSettings()
        case .bots, .groups: conversations(groups: page == .groups)
        case .tools: tools()
        case .keybindings: shortcuts()
        case .permissions:
            content.children.append(Self.card("Notifications", "Choose how Windows shows alerts for new replies.",
                icon: "EA8F", control: button("Open Settings") { Browser.openNotificationSettings() }))
            noodletPermissions()
        case .companions: companions()
        case .update: updates()
        case .hub: hubSections()
        }
    }

    /// How many of the page's rows need attention, as the Mac badges its tabs: harnesses, or tools here and on joined Hubs.
    private func needingAttention(_ page: Page) -> Int {
        switch page {
        case .harness: runtime.harnessesNeedingAttention
        case .tools: (runtime.connections + hubs.hubs.chats.filter(\.isConnected).flatMap(\.connections)).count { $0.problem != nil }
        default: 0
        }
    }

    /// Keeps the overview row's badge current until another page shows.
    private func followBadge(of page: Page, on row: Button, pageShown: Int) {
        guard pageShown == shown, let grid = row.content as? Grid else { return }
        let count = withObservationTracking { needingAttention(page) } onChange: { [weak self] in
            Task { @MainActor in self?.followBadge(of: page, on: row, pageShown: pageShown) }
        }
        if grid.children.size > 3 { grid.children.removeAt(3) }
        try? AutomationProperties.setName(row, count == 0 ? page.rawValue : "\(page.rawValue), \(count) need attention")
        guard count > 0 else { return }
        grid.children.append(Xaml.load("""
        <InfoBadge xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Grid.Column="2" Value="\(count)"
                   VerticalAlignment="Center" Style="{StaticResource AttentionValueInfoBadgeStyle}"/>
        """) as! InfoBadge)
    }

    private func navigate(to page: Page?) {
        self.page = page
        show()
        _ = try? scroller.changeView(nil, 0, nil)
        if let back = backButton {
            _ = try? back.focus(.programmatic)
        } else if let first = content.children.getAt(1) as? Button {
            _ = try? first.focus(.programmatic)
        }
    }

    /// Use the same card and alignment for native toggles, pickers and action buttons.
    static func card(_ title: String, _ detail: String = "", icon: String? = nil, control: FrameworkElement? = nil) -> Grid {
        let row = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="16,12" MinHeight="60" CornerRadius="8"
              Background="{ThemeResource CardBackgroundFillColorDefaultBrush}"
              BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}" BorderThickness="1">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <StackPanel Grid.Column="1" Spacing="3" VerticalAlignment="Center">
            <TextBlock x:Name="Label" TextWrapping="Wrap" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            <TextBlock x:Name="Detail" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </StackPanel>
          <StackPanel x:Name="Control" Grid.Column="2" Margin="12,0,0,0" VerticalAlignment="Center"/>
        </Grid>
        """) as! Grid
        (Xaml.find(row, "Label") as TextBlock).text = title
        let caption: TextBlock = Xaml.find(row, "Detail")
        caption.text = detail
        if detail.isEmpty { caption.visibility = .collapsed }
        if let icon {
            row.children.append(Xaml.load("""
            <FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      Glyph="&#x\(icon);" FontSize="20" Width="24" Margin="0,0,16,0"/>
            """) as! FontIcon)
        }
        if let control {
            let slot: StackPanel = Xaml.find(row, "Control")
            slot.children.append(control)
            // Move the action below the label when the window or sidebar leaves too little room.
            row.sizeChanged.addHandler { sender, _ in
                MainActor.assumeIsolated {
                    guard let row = sender as? Grid else { return }
                    guard let slot = try? row.findName("Control") as? StackPanel else { return }
                    let compact = row.actualWidth < 500
                    try? Grid.setColumn(slot, compact ? 1 : 2)
                    try? Grid.setRow(slot, compact ? 1 : 0)
                }
            }
        }
        return row
    }

    private typealias Command = (String, @MainActor () async -> Void)

    private func menu(_ name: String, _ actions: [Command]) -> Button {
        let button = Button()
        let flyout = MenuFlyout()
        for (title, action) in actions {
            let item = MenuFlyoutItem()
            item.text = title
            item.click.addHandler { _, _ in MainActor.assumeIsolated { Task { @MainActor in await action() } } }
            flyout.items.append(item)
        }
        button.content = Xaml.load("""
        <FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE712;" FontSize="16"/>
        """) as! FontIcon
        try? AutomationProperties.setName(button, name)
        button.flyout = flyout
        return button
    }

    private func actions(_ items: [FrameworkElement]) -> StackPanel {
        let panel = StackPanel()
        panel.orientation = .horizontal
        panel.spacing = 8
        for item in items { panel.children.append(item) }
        return panel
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
        try? AutomationProperties.setName(control, label)
        control.isOn = value
        control.toggled.addHandler { sender, _ in
            MainActor.assumeIsolated {
                if let control = sender as? ToggleSwitch { save(control.isOn) }
            }
        }
        content.children.append(Self.card(label, control: control))
    }

    private func picker<Value: Equatable>(_ label: String, choices: [Value], current: Value,
                                          name: (Value) -> String, box: ComboBox = ComboBox(),
                                          save: @escaping @MainActor (Value) -> Void) {
        box.minWidth = 160
        box.maxWidth = 260
        try? AutomationProperties.setName(box, label)
        for choice in choices { box.items.append(name(choice)) }
        box.selectedIndex = Int32(choices.firstIndex(of: current) ?? -1)
        box.selectionChanged.addHandler { sender, _ in
            MainActor.assumeIsolated {
                guard let box = sender as? ComboBox, choices.indices.contains(Int(box.selectedIndex)) else { return }
                save(choices[Int(box.selectedIndex)])
            }
        }
        content.children.append(Self.card(label, control: box))
    }

    /// As the Mac's Update tab: the installed version with Check for Updates, then whether Noodle checks by itself.
    /// Without WinSparkle, as in a development build, the latest release's download instead.
    private func noodletPermissions() {
        var rows: [(label: String, id: String, render: (String) -> Void)] = []
        for chats in hubs.hubs.chats {
            guard let key = chats.pairing.hub?.key, let user = chats.pairing.status?.userID else { continue }
            for item in hubs.library(on: chats).cache.noodlets {
                guard let share = item.share, !share.isOwner,
                      let allowed = NoodletPlayer.internet(key, user, item.id),
                      let manifest = try? JSONDecoder().decode(NoodletManifest.self, from: item.manifest) else { continue }
                let label = "\(manifest.title) from \(share.ownerName) · \(chats.hubName)"
                let copy = item.id
                let id = key.x963.base64EncodedString() + user.uuidString + copy.uuidString
                rows.append((label, id, { [weak self] title in
                    guard let self else { return }
                    let change = self.button(allowed ? "Don’t Allow" : "Allow") { [weak self] in
                        guard let self else { return }
                        defer { self.show() }
                        guard self.hubs.hubs.chats.contains(where: { $0 === chats }),
                              chats.pairing.hub?.key == key, chats.pairing.status?.userID == user,
                              self.hubs.library(on: chats).cache.noodlets.contains(where: { $0.id == copy && $0.share == share }),
                              NoodletPlayer.internet(key, user, copy) == allowed else { return }
                        NoodletPlayer.setInternet(!allowed, key: key, user: user, copy: copy)
                    }
                    self.content.children.append(Self.card(title, allowed ? "Internet: Allowed" : "Internet: Not allowed", control: change))
                }))
            }
        }
        guard !rows.isEmpty else { return }
        heading("Shared noodlets")
        line("Changing internet access closes that copy on this PC. An allowed noodlet can send what you enter to other sites.")
        let grouped = Dictionary(grouping: rows, by: { $0.label })
        for label in grouped.keys.sorted() {
            guard let copies = grouped[label] else { continue }
            for (index, row) in copies.sorted(by: { $0.id < $1.id }).enumerated() {
                row.render(copies.count == 1 ? label : "\(label) · Copy \(index + 1)")
            }
        }
    }

    private func updates() {
        let updater = Updater.shared
        let check = button("Check for Updates") { updater.checkForUpdates() }
        check.isEnabled = updater.isRunning
        content.children.append(Self.card("Installed Version", Updater.installedVersion ?? "Development", icon: "E895", control: check))
        if updater.refusal == .managed { line(Organisation.managedText, secondary: true) }
        if updater.isRunning {
            toggle("Automatically check for updates", value: updater.automaticallyChecks) { updater.automaticallyChecks = $0 }
        } else if updater.refusal != .managed {
            content.children.append(Self.card("Latest release", "Download the latest version of Noodle for Windows. Your conversations stay on this PC.",
                control: button("Open") { Browser.open(URL(string: "https://github.com/pdparchitect/noodle/releases/latest")!) }))
        }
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
        toggle("Transcribe voice messages on this PC", value: VoiceText.choice == true) { [weak self] enabled in
            do { try VoiceText.setEnabled(enabled) }
            catch {
                guard let self else { return }
                Task { await Dialog.tell("Couldn’t remove the speech model", error.localizedDescription, over: self.over) }
            }
        }
        line("On your next recording, Noodle downloads a 148 MB speech model from Hugging Face if needed. Turning this off removes the model.", secondary: true)
        // Heard as it is chosen, as on the Mac.
        picker("Message received sound", choices: Sound.choices, current: Sound.chosen, name: { $0 }) { sound in
            Sound.chosen = sound
            Sound.reply()
        }
        toggle("Show descriptions in the @ name menu", value: MentionCandidate.showDescriptions) {
            MentionCandidate.showDescriptions = $0
        }
        line("Only public descriptions appear beside bot names.", secondary: true)
    }

    private func general() {
        let defaults = UserDefaults.standard
        picker("Generated bot names", choices: BotNameStyle.allCases, current: BotEditor.nameStyle, name: { $0.displayName }) { style in
            defaults.set(style.rawValue, forKey: BotNameStyle.defaultsKey)
            defaults.synchronize()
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
        heading("Power")
        toggle("Keep PC awake while bots work", value: runtime.coordinator.preventIdleSleepWhileWorking) { [runtime] on in
            runtime.coordinator.configurePreventIdleSleepWhileWorking(on)
            defaults.synchronize()
        }
        line("Prevents automatic idle sleep only while a bot is working. Closing the lid or choosing Sleep still suspends the PC.",
             secondary: true)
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
            content.children.append(Self.card("Every group uses the default", "Change notifications on a group’s profile to set an exception.", icon: "EA8F"))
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

    /// Whether this PC's idle bots are woken to follow up, and after how long.
    private func heartbeats() {
        let coordinator = runtime.coordinator, wake = coordinator.heartbeatConfiguration
        let interval = ComboBox()
        toggle("Wake idle bots", value: wake.isEnabled) { on in
            coordinator.configureHeartbeats(enabled: on)
            UserDefaults.standard.synchronize()
            interval.isEnabled = on
        }
        picker("Wake after", choices: wake.intervalOptions, current: wake.intervalMinutes, name: AgentHeartbeatConfiguration.intervalName,
               box: interval) { minutes in
            coordinator.configureHeartbeats(intervalMinutes: minutes)
            UserDefaults.standard.synchronize()
        }
        interval.isEnabled = wake.isEnabled
        picker("Review old tasks", choices: AgentTaskReview.dayOptions(with: coordinator.taskReviewDays), current: coordinator.taskReviewDays,
               name: AgentTaskReview.dayName) { days in
            coordinator.configureTaskReviews(everyDays: days)
            UserDefaults.standard.synchronize()
        }
        heading("Bots")
    }

    private func conversations(groups: Bool) {
        let rows = source.sections.filter { ["Bots", "Groups", "Pinned", "Unread"].contains($0.title) }
        let all = rows.flatMap(\.rows) + source.archived
        let matching = all.filter { row in
            if case .group = row.picture { return groups }
            return !groups
        }
        if !groups { heartbeats() }
        if matching.isEmpty {
            content.children.append(Self.card(groups ? "No groups yet" : "No bots yet",
                groups ? "Create a group to chat with several bots together." : "Create a bot to start a conversation.",
                icon: groups ? "E902" : "E99A"))
        }
        for row in matching {
            let location = DesktopSource.isLocal(row.id) ? "This PC" : (hubs.row(row.id)?.chats.hubName ?? "Hub")
            let open = button("Open") { [weak self] in self?.opened?(row.id) }
            guard row.isOwned else {
                content.children.append(Self.card(row.title, location, control: open))
                continue
            }
            let archived = ToggleSwitch()
            archived.onContent = "Archived"
            archived.offContent = "Active"
            try? AutomationProperties.setName(archived, "Archive \(row.title)")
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
            content.children.append(Self.card(row.title, location, control: actions([archived, open])))
        }
    }

    /// Each shortcut with what it does and its key, which a click lets the person change, as the Mac's Keybindings do:
    /// Escape cancels, Backspace clears, and the arrow beside a changed one, or its menu, resets it.
    private func shortcuts() {
        func keys(_ chord: String) -> StackPanel {
            let keys = actions([])
            for key in chord.components(separatedBy: "+") {
                let label = Xaml.load("""
                <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                        Background="{ThemeResource ControlFillColorDefaultBrush}" BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}"
                        BorderThickness="1,1,1,2" Padding="8,3" CornerRadius="4" MinWidth="30">
                  <TextBlock HorizontalAlignment="Center" Style="{StaticResource CaptionTextBlockStyle}" Text="\(MessageText.escaped(key))"/>
                </Grid>
                """) as! Grid
                keys.children.append(label)
            }
            return keys
        }
        func shortcut(_ name: String, _ chord: String) { content.children.append(Self.card(name, control: keys(chord))) }
        func change(_ item: NoodleShortcut, _ apply: (inout KeyboardShortcutPreferences) throws -> Void) {
            do {
                try Shortcuts.change(apply)
                shortcutProblems[item] = nil
            } catch {
                shortcutProblems[item] = Shortcuts.problem(error)
            }
            show()
        }
        heading("Conversations")
        for item in Shortcuts.offered {
            let definition = item.definition
            let recorder = Button()
            recorder.minWidth = 120
            recorder.horizontalContentAlignment = .center
            // The button from each event: one held by its own handlers would never go.
            func showKey(_ recorder: Button?) {
                if let text = Shortcuts.text(item) { recorder?.content = keys(text) } else { recorder?.content = "Not set" }
            }
            showKey(recorder)
            try? AutomationProperties.setName(recorder, "\(item.title) shortcut, \(Shortcuts.text(item) ?? "Not set")")
            try? ToolTipService.setToolTip(recorder, "Click, then press a shortcut. Escape cancels; Backspace clears.")
            recorder.click.addHandler { sender, _ in
                MainActor.assumeIsolated {
                    Shortcuts.isRecording = true
                    (sender as? Button)?.content = "Press a shortcut"
                }
            }
            recorder.lostFocus.addHandler { sender, _ in
                MainActor.assumeIsolated {
                    guard Shortcuts.isRecording else { return }
                    Shortcuts.isRecording = false
                    showKey(sender as? Button)
                }
            }
            recorder.previewKeyDown.addHandler { [weak self] sender, args in
                MainActor.assumeIsolated {
                    guard let self, let args, Shortcuts.isRecording else { return }
                    let code = args.key.rawValue
                    // Ctrl, Shift, Alt and the Windows keys alone wait for the key they go with.
                    if [16, 17, 18, 91, 92, 160, 161, 162, 163, 164, 165].contains(code) { return }
                    args.handled = true
                    Shortcuts.isRecording = false
                    switch code {
                    case 27: showKey(sender as? Button)
                    case 8, 46: change(item) { try $0.set(nil, for: definition) }
                    default:
                        guard let binding = Shortcuts.binding(for: Shortcuts.pressed(code)) else {
                            self.shortcutProblems[item] = Shortcuts.problem(ShortcutError.invalid)
                            return self.show()
                        }
                        if item == .chooseConversation, let text = GlobalShortcut.typed(Shortcuts.pressed(code)) {
                            self.shortcutProblems[item] = GlobalShortcut.words(.types(text), Shortcuts.text(Shortcuts.pressed(code)))
                            return self.show()
                        }
                        if let taken = Shortcuts.takenOnWindows(binding) {
                            self.shortcutProblems[item] = "That shortcut is used by \(taken)."
                            return self.show()
                        }
                        change(item) { try $0.set(binding, for: definition) }
                    }
                }
            }
            let menu = MenuFlyout()
            let defaultText = Shortcuts.key(for: item.defaultBinding).map { Shortcuts.text($0) } ?? ""
            for (title, enabled, apply) in [
                ("Reset to \(defaultText)", Shortcuts.preferences.isModified(definition), { (p: inout KeyboardShortcutPreferences) in try p.reset(definition) }),
                ("Clear Shortcut", Shortcuts.binding(for: item) != nil, { (p: inout KeyboardShortcutPreferences) in try p.set(nil, for: definition) }),
            ] as [(String, Bool, (inout KeyboardShortcutPreferences) throws -> Void)] {
                let entry = MenuFlyoutItem()
                entry.text = title
                entry.isEnabled = enabled
                entry.click.addHandler { _, _ in MainActor.assumeIsolated { change(item, apply) } }
                menu.items.append(entry)
            }
            recorder.contextFlyout = menu
            var controls: [FrameworkElement] = [recorder]
            if Shortcuts.preferences.isModified(definition) {
                let reset = Xaml.load("""
                <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{StaticResource SubtleButtonStyle}"
                        Width="32" Height="32" Padding="0" ToolTipService.ToolTip="Reset to \(MessageText.escaped(defaultText))"
                        AutomationProperties.Name="Reset \(MessageText.escaped(item.title)) to \(MessageText.escaped(defaultText))">
                  <FontIcon Glyph="&#xE7A7;" FontSize="14"/>
                </Button>
                """) as! Button
                reset.click.addHandler { _, _ in MainActor.assumeIsolated { change(item) { try $0.reset(definition) } } }
                controls.insert(reset, at: 0)
            }
            var problem = shortcutProblems[item]
            if item == .chooseConversation, problem == nil, let found = Shortcuts.global?.problem, let key = Shortcuts.text(item) {
                problem = GlobalShortcut.words(found, key)
            }
            let detail = [item.summary, problem].compactMap { $0 }.joined(separator: "\n")
            content.children.append(Self.card(item.title, detail, control: actions(controls)))
        }
        shortcut("Settings", Shortcuts.text(Shortcuts.settings))
        shortcut("Full Screen", "F11")
        heading("Writing messages")
        shortcut("Send", "Enter")
        shortcut("New line", "Shift+Enter")
        shortcut("Send immediately", "Ctrl+Enter")
        shortcut("Complete an @ name", "Tab or Enter")
        footer.visibility = .visible
        let restore = button("Restore Defaults") { [weak self] in
            Shortcuts.isRecording = false
            try? Shortcuts.change { $0.resetAll() }
            self?.shortcutProblems = [:]
            self?.show()
        }
        restore.isEnabled = !Shortcuts.preferences.isDefault
        try? Grid.setColumn(restore, 1)
        footer.children.append(restore)
    }

    private func companions() {
        let project = "https://github.com/pdparchitect/noodle/tree/main/"
        for (name, icon, detail) in [
            ("Applet", "ECA5", "Create and run small apps, games and websites."),
            ("Computer", "E7F8", "Give bots desktops and terminals for working with files."),
            ("Browser", "E774", "Give bots persistent browsers for websites and signed-in accounts.")
        ] {
            content.children.append(Self.card("Noodle \(name)", detail + " Available on Mac.", icon: icon,
                control: button("View project") { Browser.open(URL(string: project + name)!) }))
        }
        content.children.append(Self.card("Noodle Mobile", "Chat with bots on your Hub from iPhone and iPad. Requires iOS 26 or later.",
            icon: "E8EA", control: button("Join Beta") { Browser.open(URL(string: "https://testflight.apple.com/join/wYKkNSP9")!) }))
    }

    private func harnessSettings() {
        footer.visibility = .visible
        let cards = HarnessCards(runtime: runtime, footerIn: footer)
        self.cards = cards
        content.children.append(cards.root)
        Task { @MainActor [runtime] in await runtime.checkHarnesses() }
    }

    // MARK: Tools

    /// Show connections together. Keep the owner alongside each entry so editing a tool cannot
    /// change a namesake on another machine. A slow or disconnected Hub never blocks local actions.
    private func tools() {
        let add = button("Add from Catalog…") { [weak self] in
            guard let self else { return }
            await work.addFromCatalog(on: runtime)
            if page == .tools { show() }
        }
        let custom = button("Add Custom…") { [weak self] in
            guard let self else { return }
            await work.editConnection(nil, on: runtime)
            if page == .tools { show() }
        }
        var options: [Command] = []
        for chats in hubs.hubs.chats where chats.isConnected {
            options.append(("Add from Catalog on \(chats.hubName)…", { [weak self] in
                await self?.work.addFromCatalog(on: chats)
                if self?.page == .tools { self?.show() }
            }))
            options.append(("Add Custom on \(chats.hubName)…", { [weak self] in
                await self?.work.editConnection(nil, on: chats)
                if self?.page == .tools { self?.show() }
            }))
        }
        options.append(("Refresh", { [weak self] in self?.show() }))
        content.children.append(actions([add, custom, menu("More tool actions", options)]))
        if let problem = runtime.toolCredentialProblem { line(problem) }
        heading("Connections")
        let list = StackPanel()
        list.spacing = 8
        content.children.append(list)
        let joined = hubs.hubs.chats
        var loading = joined.filter(\.isConnected).count
        var errors = joined.filter { !$0.isConnected }.map { "\($0.hubName) is offline." }
        func updateList() {
            list.children.clear()
            var entries: [(connection: LinkConnection, owner: any ToolActions, place: String)] =
                runtime.connections.map { ($0, runtime, "This PC") }
            for chats in joined where chats.isConnected {
                for item in chats.connections { entries.append((item, chats, chats.hubName)) }
            }
            for entry in entries.sorted(by: { $0.connection.draft.name.localizedStandardCompare($1.connection.draft.name) == .orderedAscending }) {
                let (connection, owner, place) = entry
                // The Mac's words for where it stands, with why it needs attention on a line of its own.
                let status = connection.problem != nil ? "Needs attention" : connection.signedIn ? "Connected" : "Sign-in required"
                let assignments = connection.botIDs.count
                let usage = assignments == 1 ? "1 bot" : "\(assignments) bots"
                let detail = [[joined.isEmpty ? nil : place, status, usage].compactMap { $0 }.joined(separator: " · "), connection.problem]
                    .compactMap { $0 }.joined(separator: "\n")
                var commands: [Command] = [
                    ("Edit…", { [weak self] in
                        await self?.work.editConnection(connection, on: owner)
                        if self?.page == .tools { self?.show() }
                    }),
                    ("Bots…", { [weak self] in
                        await self?.work.showAssignments(connection, on: owner)
                        if self?.page == .tools { self?.show() }
                    }),
                    ("Delete…", { [weak self] in
                        await self?.work.deleteConnection(connection, on: owner)
                        if self?.page == .tools { self?.show() }
                    })
                ]
                let login = connection.signedIn ? "Reconnect" : "Sign In"
                let signIn: @MainActor () async -> Void = { [weak self] in
                    await self?.work.signIn(connection, on: owner)
                    if self?.page == .tools { self?.show() }
                }
                var controls: [FrameworkElement] = []
                if let local = owner as? LocalRuntime, local.offersSignOut(connection) {
                    commands.insert(("Sign Out", { [weak self] in
                        let problem = await local.signOut(connection)
                        guard let self else { return }
                        if let problem { await Dialog.tell("Signed Out", problem, over: self.over) }
                        if self.page == .tools { self.show() }
                    }), at: 0)
                }
                if connection.signedIn { commands.insert((login, signIn), at: 0) }
                else { controls.append(button(login, signIn)) }
                controls.append(menu("Manage \(connection.draft.name)", commands))
                list.children.append(Self.card(connection.draft.name, detail, icon: "E90F", control: actions(controls)))
            }
            if loading > 0 {
                list.children.append(Self.text("Checking connections…"))
            } else if entries.isEmpty {
                list.children.append(Self.card("No connections yet", "Add a tool, then choose which bots can use it.", icon: "E90F"))
            }
            for error in errors { list.children.append(Self.text(error)) }
        }
        updateList()
        for chats in joined where chats.isConnected {
            Task { @MainActor in
                do { try await chats.loadConnections() }
                catch { errors.append("\(chats.hubName) · \(error.localizedDescription)") }
                loading -= 1
                updateList()
            }
        }
    }

    // MARK: Hubs

    private func hubSections() {
        heading("This PC")
        let section = DesktopHubSection(runtime: runtime, over: over) { [weak self] invitation in
            await self?.showLink(invitation, title: "Add a Device",
                message: "Open this private link in Noodle on your other device within 15 minutes. Anyone with the link can access your bots.")
        }
        desktopHub = section
        content.children.append(section.root)
        if hubs.hasHubs { heading("Joined Hubs") }
        for chats in hubs.hubs.chats {
            let status = chats.pairing.status
            var commands: [Command] = [("Your Picture…", { [weak self] in await self?.choosePicture(on: chats) })]
            if chats.pairing.avatar?.image != nil || chats.pairing.avatar?.imageDigest != nil {
                commands.append(("Remove Picture", { [weak self] in await self?.perform { try await chats.pairing.setAvatar(nil) } }))
            }
            if status?.isAdmin == true, status?.acceptsNoodlets != nil {
                commands.append(("Shared Noodlets…", { [weak self] in
                    guard let self else { return }
                    await NoodletSharing.administer(chats, hubs: self.hubs, root: self.root)
                }))
            }
            commands.append(("Connection Details…", { [weak self] in
                guard let self else { return }
                let endpoints = (chats.pairing.hub?.endpoints ?? []) + (chats.pairing.hub?.deviceEndpoints ?? [])
                await HubConnectionDetails.show(chats.pairing.routeHistory, endpoints: endpoints, isConnected: chats.isConnected, over: self.over)
            }))
            commands.append(("Leave Hub…", { [weak self] in await self?.leave(chats) }))
            var controls: [FrameworkElement] = []
            if status?.canPairDevices == true {
                controls.append(button("Pair Another Device…") { [weak self] in await self?.pair(on: chats) })
            }
            controls.append(menu("Manage \(chats.hubName)", commands))
            let card = Self.card(chats.hubName, Self.connection(of: chats), icon: "E968", control: actions(controls))
            content.children.append(card)
            followConnection(of: chats, in: Xaml.find(card, "Detail"), pageShown: shown)
            if status?.isAdmin == true { people(chats) }
        }
        heading(hubs.hasHubs ? "Join Another Hub" : "Noodle Hubs")
        content.children.append(Self.card("Join with an invitation", "Paste a link shared by the Hub owner.", icon: "E71B",
            control: button("Join Hub…") { [weak self] in await self?.join() }))
    }

    private static func connection(of chats: HubChats) -> String {
        [chats.isConnected ? "Connected" : "Not connected", chats.pairing.status.map { "\($0.userName) · \($0.planName)" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Keeps a joined Hub's card saying whether it is connected now, not when the page opened, until another page shows.
    private func followConnection(of chats: HubChats, in detail: TextBlock, pageShown: Int) {
        guard pageShown == shown else { return }
        withObservationTracking {
            detail.text = Self.connection(of: chats)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followConnection(of: chats, in: detail, pageShown: pageShown) }
        }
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
        guard await Dialog.ask("Leave \(chats.hubName)?", "This PC will forget the connection. You’ll need another invitation to reconnect.",
                               confirm: "Leave", over: over) == .primary else { return }
        let pairing = chats.pairing.directory
        hubs.library(on: chats).cache.forgetShares()
        hubs.hubs.leave(chats)
        do { try forgetDrafts?(pairing.appendingPathComponent("Drafts", isDirectory: true)) }
        catch { hubs.leftDrafts.remember(pairing) }
        show()
    }

    func join() async {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Join Hub"
                       PrimaryButtonText="Join" CloseButtonText="Cancel" DefaultButton="Primary">
          <StackPanel Spacing="10" MinWidth="280" MaxWidth="460">
            <TextBox x:Name="Invitation" Header="Invitation link" PlaceholderText="Paste your link" TextWrapping="Wrap" MinHeight="76" MaxHeight="180"/>
            <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed" Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
          </StackPanel>
        </ContentDialog>
        """, over: over)
        let invitation: TextBox = Xaml.find(dialog, "Invitation"), problem: TextBlock = Xaml.find(dialog, "Problem")
        while true {
            switch await Dialog.show(dialog) {
            case .primary:
                guard let error = await hubs.join(invitation.text) else { return show() }
                problem.text = error
                problem.visibility = .visible
                // Only a Hub that no address reached; an invitation that is no longer valid says so itself.
                dialog.secondaryButtonText = hubs.hubs.memberships.unreachableInvitation == nil ? "" : "Connection Details…"
            case .secondary:
                guard let tried = hubs.hubs.memberships.unreachableInvitation, let history = hubs.hubs.memberships.joiningRoutes else { return }
                await HubConnectionDetails.show(history, endpoints: tried.endpoints, isConnected: false, over: over)
            default: return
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
                let tags = LinkUserTag.tags(isAdmin: user.isAdmin, isSuspended: user.isSuspended).map(\.title)
                let noHarness = users.plans.first { $0.id == user.plan }?.noHarness == true
                let words = ([user.name, users.planName(of: user), noHarness ? "No Harness" : nil].compactMap { $0 } + tags).joined(separator: " · ")
                var controls: [FrameworkElement] = [button("Invite…") { [self] in
                    guard let invitation = await users.invite(user) else {
                        return await Dialog.tell("That didn't work", users.error ?? "The Hub made no invitation.", over: over)
                    }
                    await showLink(invitation, title: "Invite \(user.name)",
                                   message: "Send \(user.name) this link. It pairs one device and works for 15 minutes.")
                }]
                if !user.isAdmin {
                    controls.append(button("Remove") { [self] in
                        guard await Dialog.ask("Remove \(user.name)?", "Their bots, devices and conversations are removed from the Hub.",
                                               confirm: "Remove", over: over) == .primary else { return }
                        await users.remove(user)
                        show()
                    })
                }
                list.children.append(Self.card(words, icon: "E77B", control: actions(controls)))
            }
        }
    }

    private static func text(_ words: String) -> TextBlock {
        let block = TextBlock()
        block.textWrapping = .wrap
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
