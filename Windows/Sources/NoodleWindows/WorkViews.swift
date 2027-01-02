// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleCore
import NoodleRuntime
import NoodleWallpaperCore
import WindowsFoundation
import WinSDK
import WinUI

/// What bots work with, each in a dialog over the window: a call held for approval, the
/// person's tool connections and their sign-in, which tools a bot may use, whom a bot is shared with, and Set Away.
@MainActor final class WorkViews {
    /// The joined Hubs, for sharing, Away and forwarding.
    private let hubs: HubSource?
    /// This PC's bots, which are told the person is away too.
    private let local: LocalRuntime?
    private let root: UIElement

    init(hubs: HubSource?, local: LocalRuntime? = nil, root: UIElement) {
        self.hubs = hubs
        self.local = local
        self.root = root
    }

    private func dialog(_ title: String, primary: String? = nil, secondary: String? = nil, close: String, content: String) -> ContentDialog {
        let primaryText = primary.map { #" PrimaryButtonText="\#(MessageText.escaped($0))" DefaultButton="Primary""# } ?? ""
        let secondaryText = secondary.map { #" SecondaryButtonText="\#(MessageText.escaped($0))""# } ?? ""
        return Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="\(MessageText.escaped(title))"\(primaryText)\(secondaryText)
                       CloseButtonText="\(MessageText.escaped(close))">
          <ScrollViewer MaxHeight="520">
            <StackPanel x:Name="Body" Spacing="10" MinWidth="380">\(content)
              <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed"
                         Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            </StackPanel>
          </ScrollViewer>
        </ContentDialog>
        """, over: root)
    }

    private func text(_ words: String, style: String = "BodyTextBlockStyle", secondary: Bool = false, code: Bool = false) -> TextBlock {
        let block = Xaml.load("""
        <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TextWrapping="Wrap" IsTextSelectionEnabled="True"
                   Style="{StaticResource \(style)}"\(secondary ? #" Foreground="{ThemeResource TextFillColorSecondaryBrush}""# : "")\(
                   code ? #" FontFamily="Cascadia Mono, Consolas""# : "")/>
        """) as! TextBlock
        block.text = words
        return block
    }

    /// A button made here rather than found in a dialog's markup, whose clicks do not always arrive.
    private func button(_ title: String, _ action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
        return button
    }

    private func fail(_ dialog: ContentDialog, _ error: Swift.Error) {
        let problem: TextBlock = Xaml.find(dialog, "Problem")
        problem.text = error.localizedDescription
        problem.visibility = .visible
    }

    // MARK: Approvals

    /// A held call of a Hub's bot, decided through its Hub.
    func showApproval(_ held: HubSource.Held) async {
        await showApproval(tool: held.approval.tool, providerTitle: held.approval.providerTitle, toolDescription: held.approval.toolDescription,
                           inputLines: held.approval.inputLines, bot: held.bot.draft.name, reason: held.approval.reason) { approve in
            try await held.chats.decide(held.approval, of: held.bot, approve: approve)
        }
    }

    /// A held call of this PC's bots, decided through its desk, with the ⋯ menu for deciding several calls as the Mac's
    /// popover has: `all` is every call the sidebar lists.
    func showApproval(_ approval: AgentApproval, of group: AgentApprovalGroup, all: [(agent: AgentRecord, approval: AgentApproval)],
                      desk: AgentApprovalDesk, openConversation: (() -> Void)?) async {
        await showApproval(tool: approval.tool, providerTitle: approval.providerTitle, toolDescription: approval.toolDescription,
                           inputLines: approval.inputLines, bot: group.agent.displayName, reason: approval.reason,
                           extras: { done in
            var elements: [UIElement] = []
            if let menu = Self.severalMenu(desk: desk, group: group, all: all, done: done) { elements.append(menu) }
            if let openConversation { elements.append(self.button("Open Conversation") { done(); openConversation() }) }
            return elements
        }) { approve in
            try await desk.settle(approval.id, of: group.agent.id, approve: approve)
        }
    }

    /// A held call in full: exactly what will run and the bot's reason, marked as its own words. `extras` are buttons
    /// under it, given what closes the dialog.
    private func showApproval(tool: String, providerTitle: String, toolDescription: String, inputLines: [(name: String, value: String)],
                              bot: String, reason: String, extras: ((@escaping @MainActor () -> Void) -> [UIElement])? = nil,
                              decide: @escaping @MainActor (Bool) async throws -> Void) async {
        let dialog = dialog(CallText.visible(tool), primary: "Approve", secondary: "Decline", close: "Cancel", content: "")
        // Return must not run a call unread.
        dialog.defaultButton = .close
        let body: StackPanel = Xaml.find(dialog, "Body")
        var index: UInt32 = 0
        func add(_ element: UIElement) {
            body.children.insertAt(index, element)
            index += 1
        }
        add(text(CallText.visible(providerTitle), style: "BodyStrongTextBlockStyle"))
        // So nobody takes the first value of a long call for all of it.
        if inputLines.count > 1 { add(text("\(inputLines.count) values", secondary: true)) }
        if !toolDescription.isEmpty { add(text(CallText.visible(toolDescription), secondary: true)) }
        for line in inputLines {
            add(text(line.name, style: "CaptionTextBlockStyle", secondary: true))
            add(line.value.isEmpty ? text("(empty)", secondary: true) : text(line.value, code: true))
        }
        add(text("\(CallText.visible(bot)) says", style: "BodyStrongTextBlockStyle"))
        add(text(CallText.visible(reason)))
        var closedByExtra = false
        if let extras {
            let row = StackPanel()
            row.orientation = .horizontal
            row.spacing = 8
            for element in extras({ [weak dialog] in closedByExtra = true; try? dialog?.hide() }) { row.children.append(element) }
            if row.children.size > 0 { add(row) }
        }
        while true {
            let answer = await Dialog.show(dialog)
            guard answer != .none, !closedByExtra else { return }
            do {
                try await decide(answer == .primary)
                return
            } catch {
                fail(dialog, error)
            }
        }
    }

    /// The ⋯ button of a held call, as the Mac's: the bot's calls to this tool, every call listed, or the bot's calls to
    /// this tool for a while, and stopping that again. None when it has nothing to offer.
    static func severalMenu(desk: AgentApprovalDesk, group: AgentApprovalGroup, all: [(agent: AgentRecord, approval: AgentApproval)],
                            now: Date = Date(), done: @escaping @MainActor () -> Void) -> Button? {
        let sections = severalChoices(desk: desk, group: group, all: all, now: now)
        guard !sections.isEmpty else { return nil }
        let menu = MenuFlyout()
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.items.append(MenuFlyoutSeparator()) }
            for choice in section {
                let item = MenuFlyoutItem()
                item.text = choice.title
                item.click.addHandler { _, _ in MainActor.assumeIsolated { done(); choice.action() } }
                menu.items.append(item)
            }
        }
        let button = Button()
        // A text label keeps it as tall as the dialog's other buttons.
        button.content = "⋯"
        button.flyout = menu
        try? ToolTipService.setToolTip(button, "Decide several calls")
        try? AutomationProperties.setName(button, "Decide several calls")
        return button
    }

    /// What the ⋯ menu offers, in its sections. Nothing approves several waiting calls at once, as the sidebar shows only
    /// part of each.
    static func severalChoices(desk: AgentApprovalDesk, group: AgentApprovalGroup, all: [(agent: AgentRecord, approval: AgentApproval)],
                               now: Date) -> [[(title: String, action: @MainActor () -> Void)]] {
        guard group.approvals.count > 1 || all.count > 1 || desk.canGrant(group.agent.id) else { return [] }
        let ofGroup = group.approvals.map { (agent: group.agent, approval: $0) }, scope = ApprovalText.scope(group)
        var sections: [[(title: String, action: @MainActor () -> Void)]] = []
        if desk.canGrant(group.agent.id) {
            if let grant = desk.grant(of: group.agent.id, provider: group.provider, tool: group.tool) {
                let left = max(1, Int((grant.until.timeIntervalSince(now) / 60).rounded(.up)))
                sections.append([("Stop Auto-Approving \(scope) (\(left) min left)", { desk.revoke(grant) })])
            } else {
                sections.append(AgentApprovalGrantLength.allCases.map { length -> (title: String, action: @MainActor () -> Void) in
                    (ApprovalText.title(length), { desk.startAllowing(group, for: length) })
                })
            }
        }
        if group.approvals.count > 1 {
            sections.append([("Decline All \(group.approvals.count) from \(scope)", { desk.decideAll(ofGroup, approve: false) })])
        }
        if all.count > 1 { sections.append([("Decline All \(all.count)", { desk.decideAll(all, approve: false) })]) }
        return sections
    }

    // MARK: Tool connections

    func addFromCatalog(on chats: any ToolActions) async {
        let presets: [LinkToolPreset]
        do { presets = try await chats.toolCatalog() } catch { return await Dialog.tell("That didn't work", error.localizedDescription, over: root) }
        let dialog = dialog("Add from Catalog", close: "Cancel", content: """

              <StackPanel x:Name="List" Spacing="6"/>
        """)
        let list: StackPanel = Xaml.find(dialog, "List")
        var chosen: LinkToolPreset?
        for preset in presets {
            let name = preset.badge.map { "\(preset.name) (\($0))" } ?? preset.name
            let button = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Stretch" HorizontalContentAlignment="Left">
              <StackPanel Spacing="2">
                <TextBlock Text="\(MessageText.escaped(name))"/>
                <TextBlock Text="\(MessageText.escaped(preset.summary))" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                           Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              </StackPanel>
            </Button>
            """) as! Button
            button.click.addHandler { [weak dialog] _, _ in
                chosen = preset
                try? dialog?.hide()
            }
            list.children.append(button)
        }
        _ = await Dialog.show(dialog)
        guard let chosen else { return }
        do { try await chats.saveConnection(LinkConnectionDraft(preset: chosen)) } catch {
            await Dialog.tell("That didn't work", error.localizedDescription, over: root)
        }
    }

    /// A connection's name, address, description and instructions, new or changed.
    func editConnection(_ connection: LinkConnection?, on chats: any ToolActions) async {
        let dialog = dialog(connection == nil ? "Add Custom Tool" : "Edit Tool", primary: connection == nil ? "Add" : "Save",
                            close: "Cancel", content: """

              <TextBox x:Name="Name" Header="Name"/>
              <TextBox x:Name="Address" Header="Address" PlaceholderText="https://example.com/mcp"/>
              <TextBox x:Name="About" Header="Description"/>
              <TextBox x:Name="Instructions" Header="Instructions" AcceptsReturn="True" TextWrapping="Wrap" MinHeight="72"
                       PlaceholderText="How bots should use it"/>
        """)
        let name: TextBox = Xaml.find(dialog, "Name"), address: TextBox = Xaml.find(dialog, "Address")
        let about: TextBox = Xaml.find(dialog, "About"), instructions: TextBox = Xaml.find(dialog, "Instructions")
        name.text = connection?.draft.name ?? ""
        address.text = connection?.draft.endpoint.absoluteString ?? ""
        about.text = connection?.draft.description ?? ""
        instructions.text = connection?.draft.instructions ?? ""
        func endpoint() -> URL? {
            guard let url = URL(string: address.text.trimmingCharacters(in: .whitespaces)),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
            return url
        }
        let check = { [weak dialog] in
            dialog?.isPrimaryButtonEnabled = !name.text.trimmingCharacters(in: .whitespaces).isEmpty && endpoint() != nil
        }
        name.textChanged.addHandler { _, _ in MainActor.assumeIsolated { check() } }
        address.textChanged.addHandler { _, _ in MainActor.assumeIsolated { check() } }
        check()
        while await Dialog.show(dialog) == .primary, let url = endpoint() {
            var draft = connection?.draft ?? LinkConnectionDraft(name: "", endpoint: url)
            draft.name = name.text.trimmingCharacters(in: .whitespaces)
            draft.endpoint = url
            draft.description = about.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.instructions = instructions.text.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                try await chats.saveConnection(draft)
                return
            } catch {
                fail(dialog, error)
            }
        }
    }

    func deleteConnection(_ connection: LinkConnection, on chats: any ToolActions) async {
        let bots = connection.botIDs.compactMap { id in chats.bots.first { $0.id == id }?.draft.name }
        let losing = bots.isEmpty ? "" : " \(bots.joined(separator: ", ")) can no longer use it."
        guard await Dialog.ask("Delete \(connection.draft.name)?", "Its sign-in is deleted too.\(losing)", confirm: "Delete",
                               over: root) == .primary else { return }
        do { try await chats.deleteConnection(connection) } catch {
            await Dialog.tell("That didn't work", error.localizedDescription, over: root)
        }
    }

    /// Signs a connection in through the person's browser, which comes back to this PC's loopback when done. The
    /// dialog stays until the sign-in itself has ended, its token exchanged and the service checked, which for one that
    /// needs no browser happens without the browser coming back. Cancel stops waiting for it.
    @discardableResult func signIn(_ connection: LinkConnection, on chats: any ToolActions) async -> Bool {
        let redirect: LoopbackRedirect
        do { redirect = try LoopbackRedirect() } catch {
            await Dialog.tell("Not signed in", error.localizedDescription, over: root)
            return false
        }
        let waiting = dialog("Signing In to \(connection.draft.name)", close: "Cancel", content: """

              <TextBlock Text="Finish signing in in your browser." TextWrapping="Wrap"/>
        """)
        let outcome = SignInOutcome()
        let finishing = Task { @MainActor () -> Swift.Error? in
            do {
                try await chats.startSignIn(connection.id, redirect: redirect.url)
            } catch {
                outcome.end(error)
                try? waiting.hide()
                return error
            }
            // The browser coming back hands the sign-in on; only its failing ends the wait early.
            Task { @MainActor in
                do {
                    let callback = try await redirect.wait()
                    try await chats.finishSignIn(connection.id, callback: callback)
                } catch {
                    outcome.end(error)
                }
            }
            Task { @MainActor in
                await chats.signInEnded(connection.id)
                try? await chats.loadConnections()
                let problem = chats.connections.first { $0.id == connection.id }?.problem
                outcome.end(problem.map { LinkError($0) })
            }
            let error = await outcome.value
            try? waiting.hide()
            return error
        }
        _ = await Dialog.show(waiting)
        guard outcome.isEnded else {
            // Cancelled: stop listening for the browser. The sign-in may still end by itself, and the Tools list shows how.
            redirect.cancel()
            outcome.end(nil)
            return false
        }
        if let error = await finishing.value {
            redirect.cancel()
            await Dialog.tell("Not signed in", error.localizedDescription, over: root)
            return false
        }
        // Otherwise the browser's return address is left to finish, or to close itself when it times out: a Hub can end
        // the wait before the browser is back.
        return chats.connections.contains { $0.id == connection.id && $0.signedIn }
    }

    // MARK: A bot's tools and sharing

    /// The bots that can use a tool, each switched on or off at once, as the Mac's Settings › Tools chooses them.
    func showAssignments(_ connection: LinkConnection, on chats: any ToolActions) async {
        let dialog = dialog("Bots for \(connection.draft.name)", close: "Done", content: "")
        let body: StackPanel = Xaml.find(dialog, "Body")
        let bots = chats.bots.filter { $0.archivedAt == nil && $0.owner == nil }
            .sorted { $0.draft.name.localizedStandardCompare($1.draft.name) == .orderedAscending }
        if bots.isEmpty { body.children.insertAt(0, text("No bots yet.", secondary: true)) }
        for (index, bot) in bots.enumerated() {
            let box = CheckBox()
            box.content = bot.draft.name
            box.isChecked = connection.botIDs.contains(bot.id)
            let set = { [weak dialog] (assigned: Bool) in
                Task { @MainActor in
                    do { try await chats.setAssigned(assigned, .connection, connection.id, for: bot) } catch { if let dialog { self.fail(dialog, error) } }
                }
            }
            box.checked.addHandler { _, _ in MainActor.assumeIsolated { set(true) } }
            box.unchecked.addHandler { _, _ in MainActor.assumeIsolated { set(false) } }
            body.children.insertAt(UInt32(index), box)
        }
        _ = await Dialog.show(dialog)
    }

    /// The other people on the Hub, each to share the bot with or stop sharing it.
    func showSharing(_ bot: LinkBot, on chats: HubChats) async {
        let people: [LinkPerson]
        do { people = try await chats.people() } catch { return await Dialog.tell("That didn't work", error.localizedDescription, over: root) }
        let dialog = dialog("Share \(bot.draft.name)", close: "Done", content: "")
        let body: StackPanel = Xaml.find(dialog, "Body")
        if people.isEmpty { body.children.insertAt(0, text("Nobody else is on this Hub yet.", secondary: true)) }
        for (index, person) in people.enumerated() {
            let box = CheckBox()
            box.content = person.name
            box.isChecked = bot.sharedWith.contains(person.id)
            let set = { [weak dialog] (shared: Bool) in
                Task { @MainActor in
                    do { try await chats.setShared(shared, bot, with: person.id) } catch { if let dialog { self.fail(dialog, error) } }
                }
            }
            box.checked.addHandler { _, _ in MainActor.assumeIsolated { set(true) } }
            box.unchecked.addHandler { _, _ in MainActor.assumeIsolated { set(false) } }
            body.children.insertAt(UInt32(index), box)
        }
        _ = await Dialog.show(dialog)
    }

    // MARK: Export and import

    /// Packs this PC's bots and groups to move to another machine into one export, in a folder the person chooses, as
    /// the Mac's Export window does; `chosen` starts ticked. What was packed is archived here.
    func showExport(on runtime: LocalRuntime, choosing chosen: Set<Foundation.UUID> = [],
                    pickFolder: @escaping () async -> URL?) async {
        let bots = runtime.exportableBots, groups = runtime.exportableGroups
        guard !bots.isEmpty else {
            return await Dialog.tell("Nothing to export", "Only your own bots that are not archived can be exported.", over: root)
        }
        let dialog = dialog("Export", primary: "Export…", close: "Cancel", content: "")
        let body: StackPanel = Xaml.find(dialog, "Body")
        var index: UInt32 = 0
        func add(_ element: UIElement) {
            body.children.insertAt(index, element)
            index += 1
        }
        var chosenBots = Set(bots.map(\.id)).intersection(chosen.union(groups.filter { chosen.contains($0.id) }.flatMap(\.draft.botIDs)))
        var chosenGroups = Set(groups.map(\.id)).intersection(chosen)
        var botBoxes: [Foundation.UUID: CheckBox] = [:], groupBoxes: [Foundation.UUID: CheckBox] = [:]
        func update() { dialog.isPrimaryButtonEnabled = !chosenBots.isEmpty }
        // A group takes its bots along; a bot left out takes out the groups it is in.
        func box(_ name: String, on: Bool, _ set: @escaping (Bool) -> Void) -> CheckBox {
            let box = CheckBox()
            box.content = name
            box.isChecked = on
            box.checked.addHandler { _, _ in MainActor.assumeIsolated { set(true) } }
            box.unchecked.addHandler { _, _ in MainActor.assumeIsolated { set(false) } }
            return box
        }
        if !groups.isEmpty {
            add(text("Groups", style: "BodyStrongTextBlockStyle"))
            for group in groups {
                let made = box(group.draft.name, on: chosenGroups.contains(group.id)) { on in
                    if on {
                        chosenGroups.insert(group.id)
                        for id in group.draft.botIDs { botBoxes[id]?.isChecked = true }
                    } else {
                        chosenGroups.remove(group.id)
                    }
                    update()
                }
                groupBoxes[group.id] = made
                add(made)
            }
        }
        add(text("Bots", style: "BodyStrongTextBlockStyle"))
        for bot in bots {
            let made = box(bot.draft.name, on: chosenBots.contains(bot.id)) { on in
                if on {
                    chosenBots.insert(bot.id)
                } else {
                    chosenBots.remove(bot.id)
                    for group in groups where group.draft.botIDs.contains(bot.id) { groupBoxes[group.id]?.isChecked = false }
                }
                update()
            }
            botBoxes[bot.id] = made
            add(made)
        }
        add(text("What you export is archived here. Import the export on the other machine.", secondary: true))
        update()
        guard await Dialog.show(dialog) == .primary, let folder = await pickFolder() else { return }
        let packed = [count(chosenBots.count, "bot"), count(chosenGroups.count, "group")].filter { !$0.isEmpty }.joined(separator: " and ")
        let bundle: URL
        do {
            bundle = try runtime.export(bots: bots.map(\.id).filter(chosenBots.contains), groups: groups.map(\.id).filter(chosenGroups.contains),
                                        into: folder)
        } catch {
            return await Dialog.tell("Not exported", error.localizedDescription, over: root)
        }
        let done = self.dialog("Exported", primary: "Show in File Explorer", close: "Done", content: "")
        (Xaml.find(done, "Body") as StackPanel).children.insertAt(0, text(
            "Exported \(packed) to \(bundle.lastPathComponent) in \(folder.lastPathComponent)."))
        if await Dialog.show(done) == .primary {
            let path = bundle.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? bundle.path
            _ = ShellExecuteW(nil, "open".wide, "explorer.exe".wide, "/select,\"\(path)\"".wide, nil, SW_SHOWNORMAL)
        }
    }

    private func count(_ number: Int, _ noun: String) -> String {
        number == 0 ? "" : number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    /// Takes bots and groups exported on another machine here, from the export folder the person chooses.
    func importExport(on runtime: LocalRuntime, pickFolder: @escaping () async -> URL?) async {
        guard let bundle = await pickFolder() else { return }
        do {
            let contents = try runtime.importExport(from: bundle)
            await Dialog.tell("Imported", "Imported \(contents.summary).", over: root)
        } catch {
            await Dialog.tell("Not imported", error.localizedDescription, over: root)
        }
    }

    // MARK: Away

    /// Until when the person is away, on this PC or a joined Hub, while they are.
    var ownerAway: LinkOwnerAway? { local?.ownerAway ?? hubs?.ownerAway }

    /// Tells the person's bots, on this PC and on every joined Hub, when they will be back, with a note, as the Mac does.
    func setAway() async {
        let dialog = dialog("Set Away", primary: "Set Away", close: "Cancel", content: """

              <ComboBox x:Name="Duration" Header="Duration" MinWidth="160"/>
              <TextBox x:Name="Note" Header="Note" PlaceholderText="Note for your bots" AcceptsReturn="True" TextWrapping="Wrap"
                       MinHeight="72"/>
        """)
        let duration: ComboBox = Xaml.find(dialog, "Duration"), note: TextBox = Xaml.find(dialog, "Note")
        for hours in LinkOwnerAway.hours { duration.items.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        duration.selectedIndex = 0
        // Ctrl+Enter sets it from the note, as Command-Return does on the Mac; Enter starts a new line.
        var submitted = false
        note.previewKeyDown.addHandler { _, args in
            MainActor.assumeIsolated {
                guard let args, args.key.rawValue == 0x0D, Shortcuts.pressed(0x0D).control else { return }
                args.handled = true
                submitted = true
                try? dialog.hide()
            }
        }
        while await Dialog.show(dialog) == .primary || submitted {
            submitted = false
            let hours = LinkOwnerAway.hours[max(0, Int(duration.selectedIndex))]
            let away = LinkOwnerAway(until: Date().addingTimeInterval(TimeInterval(hours * 3600)),
                                     note: note.text.trimmingCharacters(in: .whitespacesAndNewlines))
            do {
                try local?.setOwnerAway(away)
                try await hubs?.setOwnerAway(away)
                return
            } catch {
                fail(dialog, error)
            }
        }
    }

    func back() async {
        do {
            try local?.setOwnerAway(nil)
            try await hubs?.setOwnerAway(nil)
        } catch {
            await Dialog.tell("That didn't work", error.localizedDescription, over: root)
        }
    }

    // MARK: Files and backgrounds

    /// Select one visible destination and send independently of its composer draft.
    func showForward(_ attachment: ShownAttachment, in id: String, local: StoreSource, source: ChatSource) async {
        guard let hubs else { return }
        let dialog = dialog("Forward \(attachment.filename)", primary: "Send", close: "Cancel", content: """
              <TextBox x:Name="ForwardSearch" PlaceholderText="Search" AutomationProperties.Name="Search conversations"/>
              <ListView x:Name="Targets" Height="240" SelectionMode="Single" AutomationProperties.Name="Conversations"/>
              <TextBlock x:Name="NoTargets" Text="No Conversations" HorizontalAlignment="Center"/>
              <TextBox x:Name="Words" PlaceholderText="Comment" AutomationProperties.Name="Comment" TextWrapping="Wrap"/>
        """)
        let search: TextBox = Xaml.find(dialog, "ForwardSearch"), words: TextBox = Xaml.find(dialog, "Words")
        let list: ListView = Xaml.find(dialog, "Targets"), empty: TextBlock = Xaml.find(dialog, "NoTargets")
        func targets() -> [ChatRow] {
            local.forwardTargets(leaving: id) + hubs.forwardTargets(leaving: id)
        }
        let rows = targets()
        var visible: [ChatRow] = []
        func filter(_ query: String) {
            let chosen = visible.indices.contains(Int(list.selectedIndex)) ? visible[Int(list.selectedIndex)].id : nil
            list.selectedIndex = -1
            list.items.clear()
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            visible = rows.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
            for row in visible {
                let location = hubs.row(row.id)?.chats.hubName ?? "This PC"
                list.items.append("\(row.title) · \(location)")
            }
            empty.visibility = visible.isEmpty ? .visible : .collapsed
            list.visibility = visible.isEmpty ? .collapsed : .visible
            list.selectedIndex = Int32(visible.firstIndex { $0.id == chosen } ?? -1)
            dialog.isPrimaryButtonEnabled = list.selectedIndex >= 0
        }
        list.selectionChanged.addHandler { [weak dialog, weak list] _, _ in
            MainActor.assumeIsolated { dialog?.isPrimaryButtonEnabled = (list?.selectedIndex ?? -1) >= 0 }
        }
        let token = search.textChanged.addHandler { _, _ in
            MainActor.assumeIsolated { filter(search.text) }
        }
        defer { token.dispose() }
        filter("")
        while await Dialog.show(dialog) == .primary {
            let index = Int(list.selectedIndex)
            guard visible.indices.contains(index) else { return }
            let target = visible[index].id
            do {
                guard targets().contains(where: { $0.id == target }) else { throw LinkError("This conversation is unavailable.") }
                if !DesktopSource.isLocal(id), !DesktopSource.isLocal(target) {
                    try await hubs.forward(attachment, in: id, saying: words.text, to: target)
                } else {
                    let file = try await source.file(of: attachment, in: id)
                    let name = attachment.filename
                    let copy = try await Task.detached { try Clipboard.exportFile(file, named: name) }.value
                    let localTarget = DesktopSource.isLocal(target)
                    // A Hub outbox can need the temporary file again for Retry.
                    defer { if localTarget { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) } }
                    guard targets().contains(where: { $0.id == target }) else { throw LinkError("This conversation is unavailable.") }
                    try await source.send(words.text, files: [copy], to: target, interrupt: false)
                }
                return
            } catch {
                fail(dialog, error)
            }
        }
    }

    /// Change Background…: a gradient, a picture or none behind the conversation, for every device, as the Mac's background
    /// sheet chooses it.
    func changeBackground(for subject: ProfileCard.Subject, pickPicture: @escaping () async -> URL?) async {
        let chats = subject.actions
        let initial = BackgroundChoice(subject.thread, on: chats)
        let dialog = dialog("Change Background", primary: "Save", close: "Cancel", content: "")
        let chooser = BackgroundChooser(initial, pickPicture: pickPicture)
        defer { chooser.selection.finish() }
        (Xaml.find(dialog, "Body") as StackPanel).children.insertAt(0, chooser.panel)
        dialog.isPrimaryButtonEnabled = false
        chooser.changed = { [weak dialog, weak chooser] in
            dialog?.isPrimaryButtonEnabled = chooser.map { $0.choice != initial && !$0.selection.isPreparing } ?? false
        }
        while await Dialog.show(dialog) == .primary {
            do {
                try await chats.apply(await chooser.selection.settled(), to: subject.thread)
                return
            } catch {
                fail(dialog, error)
            }
        }
    }
}

/// How a sign-in the dialog waits on ended: the first of its endings to arrive.
@MainActor private final class SignInOutcome {
    private(set) var isEnded = false
    private var error: Swift.Error?
    private var waiters: [CheckedContinuation<Swift.Error?, Never>] = []

    var value: Swift.Error? {
        get async {
            if isEnded { return error }
            return await withCheckedContinuation { waiters.append($0) }
        }
    }

    func end(_ error: Swift.Error?) {
        guard !isEnded else { return }
        isEnded = true
        self.error = error
        for waiter in waiters { waiter.resume(returning: error) }
        waiters = []
    }
}
