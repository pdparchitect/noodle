import Foundation
import HubClient
import HubLink
import NoodleWallpaperCore
import WindowsFoundation
import WinSDK
import WinUI

/// What bots work with, each in a dialog over the window: a call held for approval, a task and the Tasks list, the
/// person's tool connections and their sign-in, which tools a bot may use, whom a bot is shared with, and Set Away.
@MainActor final class WorkViews {
    /// The joined Hubs, for what only they have: tasks, sharing, Away, forwarding and backgrounds. This PC's window
    /// has only the tool dialogs.
    private let hubs: HubSource?
    private let root: UIElement
    /// Opens a conversation, by its sidebar ID.
    var opened: ((String) -> Void)?

    init(hubs: HubSource?, root: UIElement) {
        self.hubs = hubs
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

    /// A held call in full: exactly what will run and the bot's reason, marked as its own words.
    func showApproval(_ held: HubSource.Held) async {
        let dialog = dialog(held.approval.tool, primary: "Approve", secondary: "Decline", close: "Cancel", content: "")
        let body: StackPanel = Xaml.find(dialog, "Body")
        var index: UInt32 = 0
        func add(_ element: UIElement) {
            body.children.insertAt(index, element)
            index += 1
        }
        add(text(held.approval.providerTitle, style: "BodyStrongTextBlockStyle"))
        if !held.approval.toolDescription.isEmpty { add(text(held.approval.toolDescription, secondary: true)) }
        for line in held.approval.inputLines {
            add(text(line.name, style: "CaptionTextBlockStyle", secondary: true))
            add(text(line.value, code: true))
        }
        add(text("\(held.bot.draft.name) says", style: "BodyStrongTextBlockStyle"))
        add(text(held.approval.reason))
        while true {
            let answer = await Dialog.show(dialog)
            guard answer != .none else { return }
            do {
                try await held.chats.decide(held.approval, of: held.bot, approve: answer == .primary)
                return
            } catch {
                fail(dialog, error)
            }
        }
    }

    // MARK: Tasks

    private static func state(of task: LinkTask, among chats: HubChats) -> String {
        switch (task.state, task.waitingOn) {
        case (.open, _): "Open"
        case (.waiting, .you?): "Waiting on you"
        case (.waiting, .bot(let id)?): "Waiting on \(chats.bots.first { $0.id == id }?.draft.name ?? "a bot")"
        case (.waiting, nil): "Waiting"
        }
    }

    /// A task, with what the bot noted, and a field to write to the bot about it.
    func showTask(_ item: HubList.TaskRow) async {
        let bot = item.row.thread.name
        let dialog = dialog(item.task.title, primary: "Send", secondary: "Open Conversation", close: "Cancel", content: """

              <TextBox x:Name="Message" AcceptsReturn="True" TextWrapping="Wrap" MinHeight="72"/>
        """)
        let body: StackPanel = Xaml.find(dialog, "Body")
        body.children.insertAt(0, text("\(bot) · \(Self.state(of: item.task, among: item.row.chats)) · updated "
            + item.task.updatedAt.formatted(.relative(presentation: .named)), style: "CaptionTextBlockStyle", secondary: true))
        if let note = item.task.note, !note.isEmpty { body.children.insertAt(1, text(note)) }
        let message: TextBox = Xaml.find(dialog, "Message")
        message.placeholderText = "Write to \(bot) about this task"
        dialog.isPrimaryButtonEnabled = false
        message.textChanged.addHandler { [weak dialog, weak message] _, _ in
            dialog?.isPrimaryButtonEnabled = !(message?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        while true {
            switch await Dialog.show(dialog) {
            case .primary:
                do {
                    try await item.row.chats.send(message.text, to: item.row.thread, about: item.task.id)
                    return
                } catch {
                    fail(dialog, error)
                }
            case .secondary:
                opened?(HubSource.id(item.row.id))
                return
            default:
                return
            }
        }
    }

    /// Every bot's open tasks, those waiting on the person first, filtered by state and words; one opens on its own.
    func showTasks() async {
        guard let hubs else { return }
        let dialog = dialog("Tasks", close: "Close", content: """

              <StackPanel Orientation="Horizontal" Spacing="8">
                <ComboBox x:Name="Filter" MinWidth="160"/>
                <TextBox x:Name="Search" PlaceholderText="Search" MinWidth="200"/>
              </StackPanel>
              <StackPanel x:Name="List" Spacing="6"/>
              <TextBlock x:Name="None" Text="No tasks" Visibility="Collapsed" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        """)
        let filter: ComboBox = Xaml.find(dialog, "Filter"), search: TextBox = Xaml.find(dialog, "Search")
        let list: StackPanel = Xaml.find(dialog, "List"), none: TextBlock = Xaml.find(dialog, "None")
        let filters: [TaskListFilter] = [.allOpen, .waitingOnMe]
        for choice in filters { filter.items.append(choice.name) }
        filter.selectedIndex = 0
        var chosen: HubList.TaskRow?
        let fill = { [hubs] in
            list.children.clear()
            let words = search.text.trimmingCharacters(in: .whitespaces)
            let shown = hubs.hubs.tasks(filters[max(0, Int(filter.selectedIndex))]).filter { item in
                words.isEmpty || item.task.title.localizedCaseInsensitiveContains(words)
                    || (item.task.note ?? "").localizedCaseInsensitiveContains(words) || item.row.thread.name.localizedCaseInsensitiveContains(words)
            }
            none.visibility = shown.isEmpty ? .visible : .collapsed
            for item in shown {
                let button = Xaml.load("""
                <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Stretch"
                        HorizontalContentAlignment="Left">
                  <StackPanel Spacing="2">
                    <TextBlock Text="\(MessageText.escaped(item.task.title))" TextWrapping="Wrap"/>
                    <TextBlock Text="\(MessageText.escaped("\(item.row.thread.name) · \(Self.state(of: item.task, among: item.row.chats))"))"
                               Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
                  </StackPanel>
                </Button>
                """) as! Button
                button.click.addHandler { [weak dialog] _, _ in
                    chosen = item
                    try? dialog?.hide()
                }
                list.children.append(button)
            }
        }
        filter.selectionChanged.addHandler { _, _ in MainActor.assumeIsolated { fill() } }
        search.textChanged.addHandler { _, _ in MainActor.assumeIsolated { fill() } }
        fill()
        _ = await Dialog.show(dialog)
        if let chosen { await showTask(chosen) }
    }

    // MARK: Tool connections

    private enum ToolStep {
        case signIn(LinkConnection), edit(LinkConnection?), delete(LinkConnection), catalog
    }

    /// The person's connections on the Hub, how each stands, and adding, editing, signing in and deleting them.
    func showTools(on chats: any ToolActions, problem: String? = nil) async {
        try? await chats.loadConnections()
        while true {
            var step: ToolStep?
            let dialog = dialog("Tools", close: "Done", content: """

                  <StackPanel x:Name="List" Spacing="8"/>
                  <TextBlock x:Name="None" Text="No tools yet" Visibility="Collapsed"
                             Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
                  <StackPanel x:Name="Adding" Orientation="Horizontal" Spacing="8"/>
            """)
            if let problem { fail(dialog, ToolCredentialKeyError(problem)) }
            let list: StackPanel = Xaml.find(dialog, "List")
            (Xaml.find(dialog, "None") as TextBlock).visibility = chats.connections.isEmpty ? .visible : .collapsed
            func choose(_ chosen: ToolStep) {
                step = chosen
                try? dialog.hide()
            }
            for connection in chats.connections {
                let row = Xaml.load("""
                <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="6">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="\(MessageText.escaped(connection.draft.name))" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="\(MessageText.escaped(connection.problem ?? (connection.signedIn ? "Signed in" : "Not signed in")))"
                               Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"
                               TextWrapping="Wrap"/>
                  </StackPanel>
                </Grid>
                """) as! Grid
                for (column, title, chosen) in [(1, "Sign In", ToolStep.signIn(connection)), (2, "Edit…", .edit(connection)),
                                                (3, "Delete", .delete(connection))] {
                    let action = button(title) { choose(chosen) }
                    action.verticalAlignment = .center
                    try? Grid.setColumn(action, Int32(column))
                    row.children.append(action)
                }
                list.children.append(row)
            }
            let adding: StackPanel = Xaml.find(dialog, "Adding")
            adding.children.append(button("Add from Catalog…") { choose(.catalog) })
            adding.children.append(button("Add Custom…") { choose(.edit(nil)) })
            _ = await Dialog.show(dialog)
            switch step {
            case nil: return
            case .catalog?: await addFromCatalog(on: chats)
            case .edit(let connection)?: await editConnection(connection, on: chats)
            case .delete(let connection)?: await deleteConnection(connection, on: chats)
            case .signIn(let connection)?: await signIn(connection, on: chats)
            }
        }
    }

    private func addFromCatalog(on chats: any ToolActions) async {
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
    private func editConnection(_ connection: LinkConnection?, on chats: any ToolActions) async {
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

    private func deleteConnection(_ connection: LinkConnection, on chats: any ToolActions) async {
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
    private func signIn(_ connection: LinkConnection, on chats: any ToolActions) async {
        let redirect: LoopbackRedirect
        do { redirect = try LoopbackRedirect() } catch { return await Dialog.tell("Not signed in", error.localizedDescription, over: root) }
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
            return
        }
        if let error = await finishing.value {
            redirect.cancel()
            await Dialog.tell("Not signed in", error.localizedDescription, over: root)
        }
        // Otherwise the browser's return address is left to finish, or to close itself when it times out: a Hub can end
        // the wait before the browser is back.
    }

    // MARK: A bot's tools and sharing

    /// Which tools, and computers and browsers where the Hub lends any, the bot may use.
    func showBotTools(_ bot: LinkBot, on chats: any ToolActions) async {
        try? await chats.loadConnections()
        let dialog = dialog("Tools for \(bot.draft.name)", close: "Done", content: "")
        let body: StackPanel = Xaml.find(dialog, "Body")
        var index: UInt32 = 0
        for (kind, title) in [(HubChats.Tool.connection, "Tools"), (.computer, "Computers"), (.browser, "Browsers")] {
            let tools = chats.tools(kind, for: bot)
            guard !tools.isEmpty || kind == .connection else { continue }
            body.children.insertAt(index, text(title, style: "BodyStrongTextBlockStyle"))
            index += 1
            if tools.isEmpty {
                body.children.insertAt(index, text("No tools yet: add them from Tools", secondary: true))
                index += 1
            }
            for tool in tools {
                let box = CheckBox()
                box.content = tool.detail.map { "\(tool.name) (\($0))" } ?? tool.name
                box.isChecked = tool.assigned
                let set = { [weak dialog] (assigned: Bool) in
                    Task { @MainActor in
                        do { try await chats.setAssigned(assigned, kind, tool.id, for: bot) } catch { if let dialog { self.fail(dialog, error) } }
                    }
                }
                box.checked.addHandler { _, _ in MainActor.assumeIsolated { set(true) } }
                box.unchecked.addHandler { _, _ in MainActor.assumeIsolated { set(false) } }
                body.children.insertAt(index, box)
                index += 1
            }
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

    /// Tells the person's bots when they will be back, with a note.
    func setAway() async {
        guard let hubs else { return }
        let dialog = dialog("Set Away", primary: "Set Away", close: "Cancel", content: """

              <ComboBox x:Name="Duration" Header="Duration" MinWidth="160"/>
              <TextBox x:Name="Note" Header="Note" PlaceholderText="Note for your bots" AcceptsReturn="True" TextWrapping="Wrap"
                       MinHeight="72"/>
        """)
        let duration: ComboBox = Xaml.find(dialog, "Duration"), note: TextBox = Xaml.find(dialog, "Note")
        for hours in LinkOwnerAway.hours { duration.items.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        duration.selectedIndex = 0
        while await Dialog.show(dialog) == .primary {
            let hours = LinkOwnerAway.hours[max(0, Int(duration.selectedIndex))]
            do {
                try await hubs.setOwnerAway(LinkOwnerAway(until: Date().addingTimeInterval(TimeInterval(hours * 3600)),
                                                          note: note.text.trimmingCharacters(in: .whitespacesAndNewlines)))
                return
            } catch {
                fail(dialog, error)
            }
        }
    }

    func back() async {
        guard let hubs else { return }
        do { try await hubs.setOwnerAway(nil) } catch { await Dialog.tell("That didn't work", error.localizedDescription, over: root) }
    }

    // MARK: Files and backgrounds

    /// Forward…: the bots and groups a file can go to, with words to send with it; one click sends it there.
    func showForward(_ attachment: ShownAttachment, in id: String) async {
        guard let hubs else { return }
        let dialog = dialog("Forward \(attachment.filename)", close: "Cancel", content: """

              <TextBox x:Name="Words" PlaceholderText="Add a message" AcceptsReturn="True" TextWrapping="Wrap"/>
              <StackPanel x:Name="Targets" Spacing="6"/>
        """)
        let words: TextBox = Xaml.find(dialog, "Words"), targets: StackPanel = Xaml.find(dialog, "Targets")
        var chosen: String?
        for row in hubs.forwardTargets(leaving: id) {
            targets.children.append(button(row.title) { [weak dialog] in
                chosen = row.id
                try? dialog?.hide()
            })
        }
        while true {
            chosen = nil
            _ = await Dialog.show(dialog)
            guard let target = chosen else { return }
            do {
                try await hubs.forward(attachment, in: id, saying: words.text, to: target)
                return
            } catch {
                fail(dialog, error)
            }
        }
    }

    /// Change Background…: one of Noodle's gradients behind the conversation, or none, for every device.
    func changeBackground(in id: String, current: String?) async {
        guard let hubs else { return }
        let dialog = dialog("Change Background", primary: "Save", close: "Cancel", content: """

              <ComboBox x:Name="Preset" Header="Background" MinWidth="220"/>
        """)
        let box: ComboBox = Xaml.find(dialog, "Preset")
        let presets = ConversationBackgroundPreset.allCases
        box.items.append("None")
        for preset in presets { box.items.append(preset.name) }
        box.selectedIndex = Int32(presets.firstIndex { $0.rawValue == current }.map { $0 + 1 } ?? 0)
        while await Dialog.show(dialog) == .primary {
            let index = Int(box.selectedIndex)
            do {
                try await hubs.setBackground(preset: index > 0 ? presets[index - 1].rawValue : nil, in: id)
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
