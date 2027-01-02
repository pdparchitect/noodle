// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleBrand
import Observation
import NoodleCore
import WinAppSDK
import WindowsFoundation
import WinUI

/// New Bot and Edit Bot, as the Mac's bot sheet: the icon and name, then General (what it is for and its backstory) and
/// Harness (the harness, model and effort it runs on). A new bot's harness also says where it runs, this PC or a joined
/// Hub, as the Mac's harness chooser does. It saves through the place's runtime or HubClient once it takes it.
@MainActor final class BotEditor {
    /// A row of the Harness list: a place's heading, or one of the harnesses it offers.
    struct HarnessRow: Equatable {
        let title: String
        let place: Int
        /// The harness among its place's; nil for the place's heading.
        let harness: Int?
    }

    /// Each place's harnesses under its name, as the Mac's chooser lists This Mac and then each Hub: This PC's heading
    /// only once a Hub lends any, and a Hub that lends none left out. A Hub's harness says which Hub it is, as the Mac's
    /// Harness row does, since the closed list shows only the harness.
    static func harnessRows(_ places: [(name: String, harnesses: [LinkHarness])]) -> [HarnessRow] {
        let lending = places.indices.filter { !places[$0].harnesses.isEmpty }
        var rows: [HarnessRow] = []
        for place in lending {
            let (name, harnesses) = places[place]
            if place > 0 || lending.count > 1 { rows.append(HarnessRow(title: name, place: place, harness: nil)) }
            for (index, profile) in LinkHarness.profileLabels(harnesses).enumerated() {
                let title = profile.map { "\(harnesses[index].providerName) (\($0))" } ?? harnesses[index].providerName
                rows.append(HarnessRow(title: place > 0 ? "\(title) · \(name)" : title, place: place, harness: index))
            }
        }
        return rows
    }

    /// Puts the draft on `lent`, with the harness's own effort, and its own model unless a Hub's plan allows only some,
    /// when it starts on the first of them, as the Mac and Mobile do.
    static func take(_ lent: LinkHarness, into draft: inout LinkBotDraft) {
        draft.provider = lent.provider
        draft.profile = lent.profile
        draft.reasoningEffort = nil
        draft.setModel(lent.initialModel, on: lent)
    }

    /// The Model list: Default, then each model the harness offers; no Default when a Hub's plan allows only some, as on
    /// Mobile.
    static func modelChoices(on lent: LinkHarness?) -> [(id: String?, name: String)] {
        let models = (lent?.models ?? []).map { (id: Optional($0.id), name: $0.name) }
        return lent?.restrictsModels == true && !models.isEmpty ? models : [(nil, "Default")] + models
    }

    /// A new bot with `name` and, until a picture is chosen, a face that suits it and that none of `others` wears while
    /// any is left, as on the Mac and Mobile.
    static func newBot(named name: String, others: [LinkBot]) -> (draft: LinkBotDraft, face: AutomaticFace) {
        var draft = LinkBotDraft(name: name, provider: "", avatarSymbolName: "sparkles",
                                 avatarColorIndex: Int.random(in: 0..<BotAvatar.gradients.count))
        var face = AutomaticFace()
        face.follow(name: name, picture: &draft.avatarImageData, isWorn: LinkPicture.shown(by: others))
        return (draft, face)
    }

    private let places: [CreationPlace]
    private let bot: LinkBot?
    private var draft: LinkBotDraft
    /// A new bot's face, which follows its name until a picture is chosen.
    private var face = AutomaticFace()
    /// The icon picker's flyout of faces, as last built.
    private var faceFlyout: Flyout?
    /// Each place's harnesses, and the rows the Harness list shows them in.
    private let harnesses: [[LinkHarness]]
    private let rows: [HarnessRow]
    /// Where the bot is made, or is: the place of the harness chosen.
    private var place = 0
    private let dialog: ContentDialog
    private let name: TextBox, about: TextBox, backstory: TextBox
    private let harness: ComboBox, model: ComboBox, effort: ComboBox
    private var usingIcon = false
    private let avatar: Button, icons: StackPanel, problem: TextBlock
    /// The icon picker's symbol and colour buttons, as last built.
    private var symbolButtons: [Button] = [], colourButtons: [Button] = []
    /// Asks the person for a picture, with the window's picker.
    private let pickPicture: () async -> URL?
    /// Set while lists are refilled, when their selection changes are the editor's own.
    private var filling = false
    /// The conversation's background, set once the bot is saved, as the Mac's sheet does.
    private let background: BackgroundRow
    private let root: UIElement
    /// A bot of this PC's spending budget.
    private var budget: BudgetSection?
    /// The tools, computers and browsers ticked in their tabs, as the Mac's editor chooses them, and as they were.
    private var chosen: [HubChats.Tool: Set<Foundation.UUID>] = [:], assigned: [HubChats.Tool: Set<Foundation.UUID>] = [:]
    /// The boxes the person ticked or cleared in this place, kept when its tools arrive or change.
    private var changes: [HubChats.Tool: [Foundation.UUID: Bool]] = [:]
    private var toolsPlace: Int?
    /// The places whose tools have been asked for.
    private var loadedPlaces: Set<Int> = []

    /// Set while an editor is open.
    private static var isOpen = false

    /// Opens the editor for `bot` in its one place, or for a new bot in any of `places`, this PC first. Returns the bot
    /// as it was saved and where. Nothing while an editor is already open: asked for twice, as New Bot chosen through
    /// UI Automation is, it opens once.
    static func run(_ bot: LinkBot?, in places: [CreationPlace], over root: UIElement,
                    pickPicture: @escaping () async -> URL?,
                    created: (@MainActor (LinkBot, CreationPlace) async -> Void)? = nil) async -> (bot: LinkBot, place: CreationPlace)? {
        guard !isOpen, !places.isEmpty else { return nil }
        isOpen = true
        defer { isOpen = false }
        return await BotEditor(bot, in: places, over: root, pickPicture: pickPicture).run(created: created)
    }

    private init(_ bot: LinkBot?, in places: [CreationPlace], over root: UIElement, pickPicture: @escaping () async -> URL?) {
        self.places = places
        self.bot = bot
        self.pickPicture = pickPicture
        self.root = root
        background = BackgroundRow(bot.map { BackgroundChoice(.bot($0), on: places[0].chats) } ?? .none, pickPicture: pickPicture)
        let lists = places.map { $0.chats.harnesses(keeping: bot?.draft) }
        harnesses = lists
        let rows = Self.harnessRows(zip(places, lists).map { ($0.name, $1) })
        self.rows = rows
        // The first available harness, starting with the shown Hub or this PC, as the Mac starts with the first one installed.
        let first = rows.first { $0.harness != nil }
        place = first?.place ?? 0
        let lent = first.flatMap { row in row.harness.map { lists[row.place][$0] } }
        if let bot {
            draft = bot.draft
        } else {
            let style = Self.nameStyle
            let others = places.flatMap { $0.chats.bots }
            let made = Self.newBot(named: BotNameGenerator.random(style: style, avoiding: others.map(\.draft.name)), others: others)
            draft = made.draft
            face = made.face
            if let lent { Self.take(lent, into: &draft) }
        }
        dialog = Dialog.load(Self.layout(title: bot == nil ? "New Bot" : "Edit Bot", save: bot == nil ? "Create" : "Save"), over: root)
        if let host = root as? FrameworkElement {
            (Xaml.find(dialog, "Form") as StackPanel).width = min(472, max(260, host.actualWidth - 96))
            (Xaml.find(dialog, "Scroller") as ScrollViewer).maxHeight = max(180, host.actualHeight - 200)
        }
        name = Xaml.find(dialog, "Name")
        about = Xaml.find(dialog, "About")
        backstory = Xaml.find(dialog, "Backstory")
        harness = Xaml.find(dialog, "Harness")
        model = Xaml.find(dialog, "Model")
        effort = Xaml.find(dialog, "Effort")
        problem = Xaml.find(dialog, "Problem")
        // Made here: a click on a button found in a dialog's markup does not always arrive.
        avatar = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="0" Background="Transparent"
                BorderThickness="0" CornerRadius="32" AutomationProperties.Name="Change Bot Icon"
                ToolTipService.ToolTip="Change Bot Icon"/>
        """) as! Button
        // The pencil badge sits over the button's corner, outside the round button, which would clip it.
        let slot: Grid = Xaml.find(dialog, "AvatarSlot")
        slot.children.append(avatar)
        slot.children.append(Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="22" Height="22" CornerRadius="11"
              HorizontalAlignment="Right" VerticalAlignment="Bottom" IsHitTestVisible="False"
              Background="{ThemeResource AccentFillColorDefaultBrush}" BorderThickness="2"
              BorderBrush="{ThemeResource SolidBackgroundFillColorBaseBrush}">
          <FontIcon Glyph="&#xE70F;" FontSize="10" Foreground="{ThemeResource TextOnAccentFillColorPrimaryBrush}"/>
        </Grid>
        """) as! UIElement)
        icons = StackPanel()
        icons.spacing = 12
        icons.width = 252
        let flyout = Flyout()
        flyout.content = icons
        avatar.flyout = flyout
        let menu = MenuFlyout()
        for action in IconAction.allCases {
            if action == .paste { menu.items.append(MenuFlyoutSeparator()) }
            let item = MenuFlyoutItem()
            item.text = action.rawValue
            item.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.performIconAction(action) } }
            menu.items.append(item)
        }
        avatar.contextFlyout = menu
        avatar.previewKeyDown.addHandler { [weak self] _, args in MainActor.assumeIsolated {
            guard let args else { return }
            let key = Shortcuts.pressed(args.key.rawValue)
            guard key.control, !key.shift, !key.alt, key.code == 0x56 || key.code == 0x43 else { return }
            args.handled = true
            self?.performIconAction(key.code == 0x56 ? .paste : .copy)
        } }
        if bot == nil {
            let another = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="32" Height="32" Padding="0"
                    VerticalAlignment="Bottom" AutomationProperties.Name="Try Another Name" ToolTipService.ToolTip="Try Another Name">
              <FontIcon Glyph="&#xE72C;" FontSize="14"/>
            </Button>
            """) as! Button
            (Xaml.find(dialog, "AnotherName") as Grid).children.append(another)
            another.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.anotherName() } }
        }
        (Xaml.find(dialog, "BackgroundSlot") as Grid).children.append(background.button)
        if let bot, let runtime = places[0].chats as? LocalRuntime {
            let budget = BudgetSection(runtime: runtime, bot: bot.id, name: bot.draft.name)
            budget.changed = { [weak self] in self?.textChanged() }
            (Xaml.find(dialog, "General") as StackPanel).children.append(budget.root)
            self.budget = budget
        }
        background.changed = { [weak self] in
            guard let self else { return }
            self.background.report(to: self.problem)
            self.textChanged()
        }
        name.text = draft.name
        about.text = draft.publicDescription
        backstory.text = draft.backstory
        fillHarnesses()
        let tabs: SelectorBar = Xaml.find(dialog, "Tabs")
        tabs.selectionChanged.addHandler { [weak self] sender, _ in
            MainActor.assumeIsolated {
                // The bar's own choice: an item's IsSelected can still be the old one as this is raised.
                guard let chosen = ((sender as? SelectorBar)?.selectedItem as? FrameworkElement)?.name else { return }
                self?.showTab(String(chosen.dropLast(4)))
            }
        }
        name.textChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.textChanged()
                self?.followName()
            }
        }
        harness.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.harnessChosen() } }
        model.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.modelChosen() } }
        effort.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.effortChosen() } }
        // In the name, as the Mac's sheet opens: WinUI would focus the icon button, the first control, and its tooltip
        // would cover the title.
        dialog.opened.addHandler { [weak self] _, _ in MainActor.assumeIsolated { _ = try? self?.name.focus(.programmatic) } }
        textChanged()
        updateSignInHint()
        showIcon()
        fillTools()
        for (index, place) in places.enumerated() {
            if let hub = place.chats as? HubChats { followAssignments(hub, at: index) }
        }
    }

    /// A plan can change while this dialog is open. Keep edits to the other tabs.
    private func followAssignments(_ hub: HubChats, at index: Int) {
        let offered = hub.offersComputers, listed = hub.computers, browsers = hub.browsers
        let editing = bot?.id
        let computerUsers = hub.assignments(.computer, editing: editing)
        let browserUsers = hub.assignments(.browser, editing: editing)
        withObservationTracking {
            _ = (hub.offersComputers, hub.computers, hub.browsers, hub.bots)
        } onChange: { [weak self, weak hub] in
            Task { @MainActor in
                guard let self, let hub else { return }
                self.followAssignments(hub, at: index)
                guard self.place == index, offered != hub.offersComputers || listed != hub.computers || browsers != hub.browsers
                    || computerUsers != hub.assignments(.computer, editing: editing)
                    || browserUsers != hub.assignments(.browser, editing: editing) else { return }
                self.toolsPlace = nil
                self.fillTools()
            }
        }
    }

    /// What is ticked: what the bot uses, with the person's changes over it.
    static func ticked(assigned: Set<Foundation.UUID>, changes: [Foundation.UUID: Bool]) -> Set<Foundation.UUID> {
        assigned.union(changes.filter(\.value).keys).subtracting(changes.filter { !$0.value }.keys)
    }

    /// Shows the form until it is saved or cancelled; a save refused says why and keeps the form open.
    private func run(created: (@MainActor (LinkBot, CreationPlace) async -> Void)?) async -> (bot: LinkBot, place: CreationPlace)? {
        let chats = { [self] in places[place].chats }
        defer { background.finish() }
        while await Dialog.show(dialog) == .primary {
            draft.name = name.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.publicDescription = about.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.backstory = backstory.text.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                if let bot {
                    try await chats().update(bot, to: draft)
                    try await assignTools(to: bot)
                    try budget?.save()
                    await background.apply(to: .bot(bot), on: chats(), over: root)
                    return chats().bots.first { $0.id == bot.id }.map { ($0, places[place]) }
                }
                let made = try await chats().create(draft)
                await created?(made, places[place])
                // Made by now, so a tool that would not take keeps it rather than making a second one.
                do { try await assignTools(to: made) } catch {
                    await Dialog.tell("That didn't work", error.localizedDescription, over: root)
                }
                await background.apply(to: .bot(made), on: chats(), over: root)
                return (made, places[place])
            } catch {
                problem.text = error.localizedDescription
                problem.visibility = .visible
            }
        }
        return nil
    }

    /// One of General, Harness, Tools, Computers and Browsers.
    private func showTab(_ name: String) {
        for tab in ["General", "Harness", "Tools", "Computers", "Browsers"] {
            (Xaml.find(dialog, tab == "General" ? "General" : tab + "Tab") as StackPanel).visibility = tab == name ? .visible : .collapsed
        }
    }

    /// The Tools, Computers and Browsers tabs for the place the bot is made in, as the Mac's editor offers them: a box for
    /// each, ticked for those the bot uses, and Image Generation for a Hub's bot. Computers and browsers are a Hub's;
    /// this PC lends none, so their tabs show only for a Hub. A new place starts with nothing ticked.
    private func fillTools() {
        guard toolsPlace != place else { return }
        // Ticks belong to the place they were made in; refilling the same place, as its tools arrive, keeps them.
        if toolsPlace != nil { changes = [:] }
        toolsPlace = place
        // Each place's tools are asked for once it is chosen, and the tabs fill again when they come.
        if loadedPlaces.insert(place).inserted, let tools = places[place].chats as? any ToolActions {
            let asked = place
            Task { @MainActor [weak self] in
                try? await tools.loadConnections()
                guard let self, self.place == asked else { return }
                self.toolsPlace = nil
                self.fillTools()
            }
        }
        let chats = places[place].chats, hub = chats as? HubChats
        let subject = bot ?? LinkBot(id: Foundation.UUID(), conversationID: Foundation.UUID(), draft: draft, createdAt: Date())
        for (kind, name) in [(HubChats.Tool.connection, "Tools"), (.computer, "Computers"), (.browser, "Browsers")] {
            let visible = kind == .connection || (kind == .computer ? hub?.offersComputers == true : hub != nil)
            let item: SelectorBarItem = Xaml.find(dialog, name + "Item")
            if !visible, item.isSelected {
                let tabs: SelectorBar = Xaml.find(dialog, "Tabs")
                tabs.selectedItem = Xaml.find(dialog, "GeneralItem") as SelectorBarItem
            }
            item.visibility = visible ? .visible : .collapsed
            if !visible { changes[kind] = nil }
            let tools = visible ? (chats as? any ToolActions)?.tools(kind, for: subject) ?? [] : []
            assigned[kind] = Set(tools.filter(\.assigned).map(\.id))
            chosen[kind] = Self.ticked(assigned: assigned[kind] ?? [], changes: changes[kind] ?? [:])
            let panel: StackPanel = Xaml.find(dialog, name + "Tab")
            panel.children.clear()
            if kind == .connection, let hub {
                let box = CheckBox()
                box.content = "Image Generation (\(hub.pairing.status?.imageModel ?? "No model on the Hub yet"))"
                try? AutomationProperties.setName(box, "Image Generation")
                box.isChecked = draft.imageGeneration
                box.checked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.draft.imageGeneration = true } }
                box.unchecked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.draft.imageGeneration = false } }
                panel.children.append(box)
            }
            if tools.isEmpty {
                let none = TextBlock()
                none.text = kind == .connection ? "No tools yet: add them in Settings › Tools." : "None on \(places[place].name) yet."
                none.textWrapping = .wrap
                none.foreground = (Xaml.load(#"<TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>"#) as! TextBlock).foreground
                panel.children.append(none)
            }
            let assignments = hub?.assignments(kind, editing: bot?.id) ?? [:]
            for tool in tools {
                let box = CheckBox()
                let text = tool.detail.map { "\(tool.name) (\($0))" } ?? tool.name
                if let assigned = assignments[tool.id] {
                    let title = Xaml.load("""
                    <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                               TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                    """) as! TextBlock
                    title.text = text
                    try? ToolTipService.setToolTip(box, assigned.label(text))
                    box.horizontalAlignment = .stretch
                    box.horizontalContentAlignment = .stretch
                    box.content = assigned.row(title)
                    try? AutomationProperties.setName(box, assigned.label(text))
                } else {
                    box.content = text
                    try? AutomationProperties.setName(box, tool.name)
                }
                box.isChecked = chosen[kind]?.contains(tool.id) == true
                box.checked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.tick(tool.id, kind, true) } }
                box.unchecked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.tick(tool.id, kind, false) } }
                panel.children.append(box)
            }
        }
    }

    private func tick(_ id: Foundation.UUID, _ kind: HubChats.Tool, _ on: Bool) {
        changes[kind, default: [:]][id] = on
        chosen[kind] = Self.ticked(assigned: assigned[kind] ?? [], changes: changes[kind] ?? [:])
    }

    /// What was ticked or unticked in the tabs, once the bot is saved.
    private func assignTools(to bot: LinkBot) async throws {
        guard let tools = places[place].chats as? any ToolActions else { return }
        for kind in [HubChats.Tool.connection, .computer, .browser] {
            if kind == .computer, (tools as? HubChats)?.offersComputers != true { continue }
            let before = assigned[kind] ?? [], after = chosen[kind] ?? []
            for id in after.subtracting(before) { try await tools.setAssigned(true, kind, id, for: bot) }
            for id in before.subtracting(after) { try await tools.setAssigned(false, kind, id, for: bot) }
            assigned[kind] = after
        }
    }

    /// How new bots are named, as Settings › General chooses it.
    static var nameStyle: BotNameStyle {
        BotNameStyle(rawValue: UserDefaults.standard.string(forKey: BotNameStyle.defaultsKey) ?? "") ?? .real
    }

    /// Another of the names the Mac gives new bots, as its Try Another Name does.
    private func anotherName() {
        let style = Self.nameStyle
        name.text = BotNameGenerator.random(style: style, excluding: name.text, avoiding: places.flatMap { $0.chats.bots.map(\.draft.name) })
        // Another name, another face, unless a picture was chosen.
        followName(fresh: true)
        _ = try? name.focus(.programmatic)
    }

    /// Until a picture is chosen, a new bot wears a face that suits its name, as on the Mac.
    private func followName(fresh: Bool = false) {
        guard bot == nil else { return }
        let worn = draft.avatarImageData
        face.follow(name: name.text, picture: &draft.avatarImageData, isWorn: LinkPicture.shown(by: places.flatMap { $0.chats.bots }),
                    fresh: fresh)
        if draft.avatarImageData != worn { showIcon() }
    }

    private func updateSignInHint(announce: Bool = false) {
        let hint: TextBlock = Xaml.find(dialog, "SignInHint")
        let message = bot == nil ? (places[place].chats as? LocalRuntime)?.creationHint(for: draft.provider, profile: draft.profile) : nil
        let changed = hint.text != (message ?? "")
        try? AutomationProperties.setHelpText(harness, message ?? "")
        hint.text = message ?? ""
        hint.visibility = message == nil ? .collapsed : .visible
        if announce, changed, let peer = try? FrameworkElementAutomationPeer.createPeerForElement(harness) {
            try? peer.raiseNotificationEvent(.other, .mostRecent, message ?? "Sign-in warning cleared.", "NewBot.Harness")
        }
    }

    private func textChanged() {
        dialog.isPrimaryButtonEnabled = !name.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !draft.provider.isEmpty
            && !usingIcon && !background.isPreparing && budget?.isValid != false
    }

    // MARK: Harness, model and effort

    private var chosenHarness: LinkHarness? {
        harnesses[place].first { $0.provider == draft.provider && $0.profile == draft.profile }
    }

    private func fillHarnesses() {
        filling = true
        defer { filling = false }
        harness.items.clear()
        for row in rows {
            if row.harness == nil {
                // A place's name over its harnesses, which cannot be chosen itself.
                harness.items.append(Xaml.load("""
                <ComboBoxItem xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" IsEnabled="False">
                  <TextBlock Text="\(MessageText.escaped(row.title))" Style="{StaticResource CaptionTextBlockStyle}"
                             Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
                </ComboBoxItem>
                """))
            } else {
                harness.items.append(row.title)
            }
        }
        harness.selectedIndex = Int32(rows.firstIndex { row in
            row.place == place && row.harness.map { harnesses[place][$0] }.map {
                $0.provider == draft.provider && $0.profile == draft.profile
            } == true
        } ?? -1)
        if rows.isEmpty { harness.placeholderText = bot == nil ? "Install a harness in Settings" : "This Hub lends you no harness" }
        fillModels()
    }

    /// The chosen harness's models, Default first, and the chosen model's efforts.
    private func fillModels() {
        let wasFilling = filling
        filling = true
        defer { filling = wasFilling }
        let models = chosenHarness?.models ?? []
        let choices = Self.modelChoices(on: chosenHarness)
        model.items.clear()
        for choice in choices { model.items.append(choice.name) }
        model.selectedIndex = Int32(choices.firstIndex { $0.id == draft.model } ?? -1)
        model.isEnabled = !models.isEmpty
        // No Default when a Hub's plan allows only some models, so a bot on none yet asks for one, as on Mobile.
        model.placeholderText = chosenHarness?.restrictsModels == true ? "Choose" : ""
        let efforts = models.first { $0.id == draft.model }?.efforts ?? []
        effort.items.clear()
        effort.items.append("Default")
        for offered in efforts { effort.items.append(offered.name) }
        effort.selectedIndex = Int32(efforts.firstIndex { $0.id == draft.reasoningEffort }.map { $0 + 1 } ?? 0)
        effort.isEnabled = !efforts.isEmpty
    }

    private func harnessChosen() {
        guard !filling, rows.indices.contains(Int(harness.selectedIndex)) else { return }
        let row = rows[Int(harness.selectedIndex)]
        guard let index = row.harness else { return }
        let lent = harnesses[row.place][index]
        place = row.place
        Self.take(lent, into: &draft)
        updateSignInHint(announce: true)
        fillModels()
        textChanged()
        fillTools()
    }

    private func modelChosen() {
        guard !filling, let lent = chosenHarness else { return }
        let choices = Self.modelChoices(on: lent)
        let index = Int(model.selectedIndex)
        draft.setModel(choices.indices.contains(index) ? choices[index].id : nil, on: lent)
        fillModels()
    }

    private func effortChosen() {
        guard !filling else { return }
        let efforts = chosenHarness?.models.first { $0.id == draft.model }?.efforts ?? []
        let index = Int(effort.selectedIndex)
        draft.reasoningEffort = index > 0 && index <= efforts.count ? efforts[index - 1].id : nil
    }

    // MARK: Icon

    /// The avatar, and the icon picker it opens: a symbol on a colour, or a picture or face instead, as the Mac's Bot Icon
    /// sheet; choosing a symbol or colour puts the symbol back, as its Symbol side does.
    private func showIcon() {
        let picture = Picture.bot(id: bot?.id ?? UUID(), symbol: draft.avatarSymbolName, colour: draft.avatarColorIndex,
                                  image: draft.avatarImageData)
        avatar.content = BotAvatar.element(picture, name: name.text, size: 64)

        icons.children.clear()
        func heading(_ text: String) {
            let block = Xaml.load("""
            <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            """) as! TextBlock
            block.text = text
            icons.children.append(block)
        }
        /// Buttons in rows of six, the chosen one in the accent colour while the bot shows no picture. Choosing one
        /// rebuilds the picker, so the new button for the same choice takes the focus the chosen one had, from the
        /// keyboard or otherwise.
        func grid(_ count: Int, chosen: Int?, into buttons: ReferenceWritableKeyPath<BotEditor, [Button]>,
                  content: (Int) -> (element: UIElement, name: String), _ choose: @escaping (Int) -> Void) {
            var made: [Button] = []
            var row: StackPanel?
            let rows = Xaml.load(Self.iconGrid) as! StackPanel
            icons.children.append(rows)
            for index in 0..<count {
                if index % 6 == 0 {
                    let next = StackPanel()
                    next.orientation = .horizontal
                    next.spacing = 4
                    rows.children.append(next)
                    row = next
                }
                let button = Xaml.load("""
                <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="38" Height="38" Padding="0"\(
                    index == chosen ? #" Style="{StaticResource AccentButtonStyle}""# : "")/>
                """) as! Button
                let (element, name) = content(index)
                button.content = element
                try? AutomationProperties.setName(button, name)
                button.click.addHandler { [weak self] sender, _ in
                    MainActor.assumeIsolated {
                        let focus = (sender as? UIElement)?.focusState ?? .unfocused
                        choose(index)
                        guard focus != .unfocused, let self else { return }
                        _ = try? self[keyPath: buttons][index].focus(focus)
                    }
                }
                row?.children.append(button)
                made.append(button)
            }
            self[keyPath: buttons] = made
        }
        heading("Symbol")
        let symbols = LinkBotDraft.symbols
        grid(symbols.count, chosen: draft.hasPicture ? nil : symbols.firstIndex { $0 == draft.avatarSymbolName }, into: \.symbolButtons, content: { index in
            (Xaml.load("""
            <FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="\(BotAvatar.glyph(symbols[index]))" FontSize="16"/>
            """) as! FontIcon as UIElement, symbols[index])
        }) { [weak self] index in
            self?.draft.removePicture()
            self?.draft.avatarSymbolName = symbols[index]
            self?.showIcon()
        }
        heading("Colour")
        grid(BotAvatar.gradients.count, chosen: draft.hasPicture ? nil : BotAvatar.paletteIndex(draft.avatarColorIndex), into: \.colourButtons, content: { index in
            let (from, to) = BotAvatar.gradients[index]
            // In a Grid, which Swift knows, as it has no projection of Ellipse.
            return (Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="20" Height="20">
              <Ellipse>
                <Ellipse.Fill>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="\(from)" Offset="0"/>
                    <GradientStop Color="\(to)" Offset="1"/>
                  </LinearGradientBrush>
                </Ellipse.Fill>
              </Ellipse>
            </Grid>
            """) as! Grid, "Colour \(index + 1)")
        }) { [weak self] index in
            self?.draft.removePicture()
            self?.draft.avatarColorIndex = index
            self?.showIcon()
        }
        let pictures = StackPanel()
        pictures.orientation = .horizontal
        pictures.spacing = 8
        let choose = Button()
        choose.content = "Choose Picture…"
        choose.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.choosePicture() } }
        pictures.children.append(choose)
        // The Mac's ready-made faces, in a grid of their own, made as it opens.
        let faces = Button()
        faces.content = "Choose Face…"
        let flyout = Flyout()
        faceFlyout = flyout
        faces.flyout = flyout
        flyout.opening.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.faceFlyout?.content = self.faceGrid()
            }
        }
        pictures.children.append(faces)
        icons.children.append(pictures)
        let paste = Button()
        paste.content = "Paste"
        paste.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.performIconAction(.paste) } }
        icons.children.append(paste)
        if draft.hasPicture {
            let remove = Button()
            remove.content = "Remove Picture"
            remove.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.draft.removePicture()
                    self?.showIcon()
                }
            }
            icons.children.append(remove)
        }
    }

    /// A bot's faces in rows of eight, the one it wears in the accent colour, as the Mac's Choose Face… shows them.
    /// Choosing one puts it on the bot, as a chosen picture.
    private func faceGrid() -> UIElement {
        let grid = Xaml.load(Self.iconGrid) as! StackPanel
        var row: StackPanel?
        for (index, face) in BotFaces.all.enumerated() {
            if index % 8 == 0 {
                let next = StackPanel()
                next.orientation = .horizontal
                next.spacing = 4
                grid.children.append(next)
                row = next
            }
            let choice = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="48" Height="48" Padding="2"
                    CornerRadius="24"\(face.imageData == draft.avatarImageData ? #" Style="{StaticResource AccentButtonStyle}""# : "")/>
            """) as! Button
            choice.content = BotAvatar.element(.bot(id: Self.facesID, symbol: nil, colour: 0, image: face.imageData),
                                               name: "", size: 42)
            try? AutomationProperties.setName(choice, "Face \(index + 1)")
            choice.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    try? self.faceFlyout?.hide()
                    self.problem.visibility = .collapsed
                    self.draft.avatarImageData = face.imageData
                    self.draft.avatarImageDigest = nil
                    self.showIcon()
                }
            }
            row?.children.append(choice)
        }
        let scroller = Xaml.load("""
        <ScrollViewer xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" MaxHeight="360"
                      HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled"/>
        """) as! ScrollViewer
        scroller.content = grid
        return scroller
    }

    /// The faces' pictures, kept as files under one name for all of them.
    private static let facesID = UUID(uuidString: "00000000-0000-0000-0000-0000000FACE5")!

    /// The largest picture taken, as the Hub keeps pictures small.
    nonisolated static let pictureLimit = 1_000_000

    private enum IconAction: String, CaseIterable {
        case copy = "Copy Icon", save = "Save Icon As…", paste = "Paste"
    }

    private func performIconAction(_ action: IconAction) {
        guard !usingIcon, let id = root.xamlRoot?.contentIslandEnvironment?.appWindowId else { return }
        try? avatar.flyout?.hide()
        let icon = draft, filename = IconExport.filename(name.text)
        usingIcon = true
        avatar.isEnabled = false
        textChanged()
        Task { @MainActor in
            defer {
                usingIcon = false
                avatar.isEnabled = true
                textChanged()
            }
            do {
                switch action {
                case .paste:
                    guard let data = Clipboard.iconPicture() else { throw CocoaError(.fileReadUnknown) }
                    let picture = try await IconExport.pasted(data)
                    draft.avatarImageData = picture
                    draft.avatarImageDigest = nil
                    showIcon()
                case .copy, .save:
                    let export = try await IconExport.make(icon)
                    let png = try await export.png()
                    if action == .copy {
                        try Clipboard.copyIcon(png: png, dib: export.dib, owner: id.value)
                    } else {
                        let picker = FileSavePicker(id)
                        picker.suggestedFileName = (filename as NSString).deletingPathExtension
                        picker.defaultFileExtension = ".png"
                        guard let target = try await picker.pickSaveFileAsync().get(), !target.path.isEmpty else { return }
                        let url = URL(fileURLWithPath: target.path)
                        guard url.pathExtension.lowercased() == "png" else { throw CocoaError(.fileWriteInvalidFileName) }
                        try AtomicFile.write(png, to: url)
                    }
                }
                problem.visibility = .collapsed
            } catch {
                switch action {
                case .copy: problem.text = "Couldn’t copy the icon."
                case .save: problem.text = "Couldn’t save the icon. Choose a PNG filename and a writable folder."
                case .paste: problem.text = "Copy a picture or image file up to 50 MB, then paste again."
                }
                problem.visibility = .visible
            }
        }
    }

    private func choosePicture() {
        try? avatar.flyout?.hide()
        Task { @MainActor in
            guard let url = await pickPicture() else { return }
            guard let data = try? Data(contentsOf: url), data.count <= Self.pictureLimit else {
                problem.text = "Choose a picture under 1 MB."
                problem.visibility = .visible
                return
            }
            problem.visibility = .collapsed
            draft.avatarImageData = data
            draft.avatarImageDigest = nil
            showIcon()
        }
    }

    /// The rows of one of the icon picker's grids, which Tab enters once and the arrow keys move within, as a Fluent
    /// grid.
    static let iconGrid = """
    <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Spacing="4"
                XYFocusKeyboardNavigation="Enabled" TabFocusNavigation="Once"/>
    """

    static func layout(title: String, save: String) -> String {
        """
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="\(title)"
                       PrimaryButtonText="\(save)" CloseButtonText="Cancel" DefaultButton="Primary">
          <ScrollViewer x:Name="Scroller" HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled">
            <StackPanel x:Name="Form" Width="472" Spacing="16">
              <Grid ColumnSpacing="16">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <Grid x:Name="AvatarSlot" VerticalAlignment="Center"/>
                <Grid Grid.Column="1" ColumnSpacing="4" VerticalAlignment="Center">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <TextBox x:Name="Name" Header="Name" PlaceholderText="Bot name"/>
                  <Grid x:Name="AnotherName" Grid.Column="1" VerticalAlignment="Bottom"/>
                </Grid>
              </Grid>
              <SelectorBar x:Name="Tabs" AutomationProperties.Name="Bot settings">
                <SelectorBarItem x:Name="GeneralItem" Text="General" IsSelected="True"/>
                <SelectorBarItem x:Name="HarnessItem" Text="Harness"/>
                <SelectorBarItem x:Name="ToolsItem" Text="Tools"/>
                <SelectorBarItem x:Name="ComputersItem" Text="Computers"/>
                <SelectorBarItem x:Name="BrowsersItem" Text="Browsers"/>
              </SelectorBar>
              <Grid MinHeight="252">
                <StackPanel x:Name="General" Spacing="12">
                  <TextBox x:Name="About" Header="Description" PlaceholderText="What this bot does" TextWrapping="Wrap"/>
                  <TextBox x:Name="Backstory" Header="Backstory" AcceptsReturn="True" TextWrapping="Wrap" Height="132"
                           PlaceholderText="How this bot should work and what it should know"/>
                  <Grid x:Name="BackgroundSlot"/>
                </StackPanel>
                <StackPanel x:Name="HarnessTab" Spacing="12" Visibility="Collapsed">
                  <ComboBox x:Name="Harness" Header="Harness" HorizontalAlignment="Stretch"/>
                  <Grid ColumnSpacing="12">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="3*"/><ColumnDefinition Width="2*"/></Grid.ColumnDefinitions>
                    <ComboBox x:Name="Model" Header="Model" HorizontalAlignment="Stretch"/>
                    <ComboBox x:Name="Effort" Grid.Column="1" Header="Effort" HorizontalAlignment="Stretch"/>
                  </Grid>
                </StackPanel>
                <StackPanel x:Name="ToolsTab" Spacing="8" Visibility="Collapsed"/>
                <StackPanel x:Name="ComputersTab" Spacing="8" Visibility="Collapsed"/>
                <StackPanel x:Name="BrowsersTab" Spacing="8" Visibility="Collapsed"/>
              </Grid>
              <TextBlock x:Name="SignInHint" TextWrapping="Wrap" Visibility="Collapsed" Style="{StaticResource CaptionTextBlockStyle}"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed"
                         Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            </StackPanel>
          </ScrollViewer>
        </ContentDialog>
        """
    }
}

/// Where a new bot or group can be made, and where one is: this PC, or a Hub it joined.
struct CreationPlace {
    let name: String
    let chats: any ConversationEditing
    var preferred: Set<Foundation.UUID> = []

    /// Whether New Bot offers it: not a Hub whose plan for this person lends no harness. Groups it still takes.
    @MainActor var runsBots: Bool { (chats as? HubChats)?.pairing.status?.noHarness != true }
}
