// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import WinUI

/// One row of the command palette and what choosing it does, as on the Mac: a bot or group to switch to, or a command.
/// What the palette finds and in what order is NoodleCore's CommandPalette.
struct PaletteItem {
    let id: String
    let kind: CommandPaletteKind
    let title: String
    var detail = ""
    /// What else finds it: a bot's description, or the name of what a command acts on.
    var keywords: [String] = []
    var picture: Picture?
    var glyph = ""
    var shortcut: NoodleShortcut?
    var run: @MainActor () -> Void
    /// Sends a message typed after its name, for a bot or group.
    var send: (@MainActor (String) -> Void)?
    /// Not listed, but its name still keeps a message from going to another whose name it starts with.
    var isLeftOut = false
    /// Choosing it sends the message typed and opens nothing.
    var sendsOnly = false

    /// A command, acting on `target` when it names one, which it is then found by too.
    static func command(_ title: String, glyph: String, on target: String? = nil, shortcut: NoodleShortcut? = nil,
                        run: @escaping @MainActor () -> Void) -> Self {
        Self(id: "command:\(title)", kind: .command, title: title, detail: target ?? "", keywords: target.map { [$0] } ?? [],
             glyph: glyph, shortcut: shortcut, run: run)
    }

    /// The sidebar's bots and groups, the most recent first, each once: not its held calls or tasks, which open on their
    /// own, nor found messages.
    static func conversations(in sections: [ChatSection], open: @escaping @MainActor (String) -> Void,
                              send: (@MainActor (String, String) -> Void)? = nil) -> [Self] {
        var seen = Set<String>()
        let rows = sections.flatMap(\.rows).filter {
            $0.listing == nil && $0.shelf == nil && !$0.id.hasPrefix("approval/") && !$0.id.hasPrefix("task/") && !$0.id.hasPrefix("match/") && seen.insert($0.id).inserted
        }
        return rows.sorted { $0.lastActivity > $1.lastActivity }.map { row in
            let about = row.tip.components(separatedBy: "\n").first ?? ""
            let isGroup = if case .group = row.picture { true } else { false }
            var item = Self(id: row.id, kind: isGroup ? .group : .bot, title: row.title, detail: about,
                            keywords: row.tip.isEmpty ? [] : [row.tip], picture: row.picture, run: { open(row.id) })
            if let send { item.send = { send($0, row.id) } }
            return item
        }
    }

    static func listing(_ item: LibraryListing, bots: [String], open: @escaping @MainActor (String) -> Void) -> Self {
        let kind: CommandPaletteKind = switch item.kind {
        case .noodlet: .noodlet
        case .computer: .machine
        case .browser: .browser
        }
        return Self(id: item.sidebarID, kind: kind, title: item.title,
                    detail: item.detail ?? (item.kind == .noodlet ? bots.joined(separator: ", ") : ""),
                    keywords: bots + [item.category, item.detail].compactMap { $0 }, glyph: item.glyph, run: { open(item.sidebarID) })
    }

    /// What a conversation's command does, given with the conversation it names.
    enum Action: Equatable {
        case openInNewWindow, floatOnTop, pin(Bool), stop, archive
    }

    /// The commands of the sidebar's menu and the profile for the conversation `row`, as the Mac's palette lists them,
    /// each naming it and acting on it.
    static func commands(on row: ChatRow, canPin: Bool = true, canStop: Bool, edit: [Self], delete: Self?,
                         act: @escaping @MainActor (Action, String) -> Void) -> [Self] {
        let name = row.title, id = row.id
        var items: [Self] = [
            .command("Open in New Window", glyph: "\u{E8A7}", on: name) { act(.openInNewWindow, id) },
            .command("Float on Top", glyph: "\u{E7C4}", on: name) { act(.floatOnTop, id) },
        ]
        if canPin {
            items.append(.command(row.isPinned ? "Unpin" : "Pin", glyph: row.isPinned ? "\u{E77A}" : "\u{E718}", on: name) { act(.pin(!row.isPinned), id) })
        }
        items += edit
        if canStop { items.append(.command("Stop", glyph: "\u{E71A}", on: name, shortcut: .stopBot) { act(.stop, id) }) }
        if row.isOwned {
            let noun = if case .group = row.picture { "Group" } else { "Bot" }
            items.append(.command("Archive " + noun, glyph: "\u{E7B8}", on: name) { act(.archive, id) })
            if let delete { items.append(delete) }
        }
        return items
    }

    var entry: CommandPaletteEntry<String> {
        CommandPaletteEntry(id: id, kind: kind, title: title, keywords: keywords, takesMessages: send != nil && !isLeftOut)
    }

    /// The items `text` finds, best first. With a message, choosing one opens it as well, unless the caller only sends.
    static func results(_ items: [Self], for text: String, opensAfterSending: Bool = true) -> [Self] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = items.map(\.entry)
        guard let message = CommandPalette.message(in: text, to: entries) else {
            return CommandPalette.results(entries, for: text).compactMap { byID[$0.id] }.filter { !$0.isLeftOut }
        }
        return message.recipients.compactMap { byID[$0.id] }.map { item in
            var row = item
            row.detail = "Send “\(message.body)”"
            row.sendsOnly = !opensAfterSending
            row.run = {
                if opensAfterSending { item.run() }
                item.send?(message.body)
            }
            return row
        }
    }
}

/// Two Hubs can have identically named bots. Keep the chosen row while the person adds their message.
struct PaletteSelection {
    private var accepted: (prefix: String, id: String)?

    mutating func index(in items: [PaletteItem], for text: String) -> Int32 {
        if let accepted, text.hasPrefix(accepted.prefix), let index = items.firstIndex(where: { $0.id == accepted.id }) {
            return Int32(index)
        }
        accepted = nil
        return items.isEmpty ? -1 : 0
    }

    mutating func move(to item: PaletteItem) { accepted?.id = item.id }

    mutating func accept(_ completion: CommandPalette.Completion, for item: PaletteItem) {
        accepted = (completion.replacement, item.id)
    }

    static func completion(_ text: String, for item: PaletteItem, caret: Int32, length: Int32,
                           composing: Bool) -> CommandPalette.Completion? {
        guard !composing, caret == text.utf16.count, length == 0 else { return nil }
        return CommandPalette.completion(in: text, for: item.entry)
    }
}

/// The palette over a window, in a dialog, as Windows apps search their commands. A command runs once the palette has
/// gone, so one that opens a dialog can.
@MainActor enum CommandPaletteDialog {
    static func show(_ items: [PaletteItem], over root: UIElement) async {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{StaticResource DefaultContentDialogStyle}"/>
        """, over: root)
        let panel = PalettePanel()
        panel.root.width = 500
        dialog.content = panel.root
        var chosen: PaletteItem?
        panel.chose = { chosen = $0; try? dialog.hide() }
        panel.cancelled = { try? dialog.hide() }
        dialog.opened.addHandler { _, _ in MainActor.assumeIsolated { panel.focus() } }
        panel.show(items)
        _ = await Dialog.show(dialog)
        chosen?.run()
    }
}

/// A search field over what it finds, for the palette and the quick launcher. The arrow keys move through the list, Enter
/// chooses, Tab finishes a name and Escape cancels.
@MainActor final class PalettePanel {
    let root: Grid
    var chose: ((PaletteItem) -> Void)?
    var cancelled: (() -> Void)?
    private let field: TextBox, list: ListView, empty: TextBlock, hint: TextBlock
    private let opensAfterSending: Bool
    private var items: [PaletteItem] = [], shown: [PaletteItem] = []
    private var selection = PaletteSelection(), composing = false

    init(opensAfterSending: Bool = true) {
        self.opensAfterSending = opensAfterSending
        root = Xaml.load(Self.markup) as! Grid
        field = Xaml.find(root, "Field")
        list = Xaml.find(root, "Results")
        empty = Xaml.find(root, "Empty")
        hint = Xaml.find(root, "Hint")
        field.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.fill() } }
        field.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.suggest() } }
        field.gotFocus.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.suggest() } }
        field.lostFocus.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.suggest() } }
        field.textCompositionStarted.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.compose(true) } }
        field.textCompositionEnded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.compose(false) } }
        field.previewKeyDown.addHandler { [weak self] _, args in MainActor.assumeIsolated { self?.pressed(args) } }
    }

    /// Starts over with these, and nothing typed.
    func show(_ items: [PaletteItem]) {
        self.items = items
        selection = PaletteSelection()
        composing = false
        if !field.text.isEmpty { field.text = "" }
        fill()
    }

    func focus() { _ = try? field.focus(.programmatic) }

    private func compose(_ composing: Bool) {
        self.composing = composing
        suggest()
    }

    private func completion() -> CommandPalette.Completion? {
        let index = Int(list.selectedIndex)
        guard field.focusState != .unfocused, shown.indices.contains(index) else { return nil }
        return PaletteSelection.completion(field.text, for: shown[index], caret: field.selectionStart,
                                           length: field.selectionLength, composing: composing)
    }

    private func suggest() {
        let offer = completion()
        hint.visibility = offer == nil ? .collapsed : .visible
        try? AutomationProperties.setHelpText(field, offer.map { "Tab to complete as \($0.replacement)" } ?? "")
    }

    private func choose(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        chose?(shown[index])
    }

    private func fill() {
        shown = PaletteItem.results(items, for: field.text, opensAfterSending: opensAfterSending)
        list.items.clear()
        for (index, item) in shown.enumerated() {
            let row = Self.row(item)
            row.tapped.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.choose(index) } }
            list.items.append(row)
        }
        list.selectedIndex = selection.index(in: shown, for: field.text)
        if let item = list.selectedItem { try? list.scrollIntoView(item) }
        suggest()
        empty.visibility = shown.isEmpty ? .visible : .collapsed
    }

    private func pressed(_ args: KeyRoutedEventArgs?) {
        guard let args, !composing else { return }
        switch args.key.rawValue {
        case 0x09:
            let key = Shortcuts.pressed(args.key.rawValue)
            guard !key.shift, !key.control, !key.alt, let offer = completion() else { return }
            args.handled = true
            selection.accept(offer, for: shown[Int(list.selectedIndex)])
            try? field.selectAll()
            field.selectedText = offer.replacement
            field.selectionStart = Int32(offer.replacement.utf16.count)
            field.selectionLength = 0
        case 0x26, 0x28:
            args.handled = true
            guard !shown.isEmpty else { return }
            let step: Int32 = args.key.rawValue == 0x26 ? -1 : 1
            list.selectedIndex = min(max(list.selectedIndex + step, 0), Int32(shown.count - 1))
            selection.move(to: shown[Int(list.selectedIndex)])
            suggest()
            if let item = list.selectedItem { try? list.scrollIntoView(item) }
        case 0x0D:
            args.handled = true
            choose(Int(list.selectedIndex))
        case 0x1B:
            args.handled = true
            cancelled?()
        default: break
        }
    }

    private static func row(_ item: PaletteItem) -> Grid {
        let detail = item.detail.isEmpty ? "" : """
        <TextBlock Text="\(MessageText.escaped(item.detail))" TextTrimming="CharacterEllipsis" MaxLines="1"
                   Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        """
        let shortcut = item.shortcut.flatMap { Shortcuts.text($0) }.map {
            #"<TextBlock Grid.Column="2" Text="\#(MessageText.escaped($0))" VerticalAlignment="Center" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>"#
        } ?? ""
        let row = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" MinHeight="40" Padding="0,2" ColumnSpacing="10" Background="Transparent"
              AutomationProperties.Name="\(MessageText.escaped(item.detail.isEmpty ? item.title : item.title + ", " + item.detail))">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="24"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Grid x:Name="Picture" Width="24" Height="24" VerticalAlignment="Center">
            <FontIcon Glyph="\(item.glyph)" FontSize="16" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </Grid>
          <StackPanel Grid.Column="1" VerticalAlignment="Center">
            <TextBlock Text="\(MessageText.escaped(item.title))" TextTrimming="CharacterEllipsis" MaxLines="1"/>
            \(detail)
          </StackPanel>
          \(shortcut)
        </Grid>
        """) as! Grid
        if let picture = item.picture {
            let holder: Grid = Xaml.find(row, "Picture")
            holder.children.clear()
            holder.children.append(BotAvatar.element(picture, name: item.title, size: 24))
        }
        return row
    }

    private static let markup = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" RowSpacing="8">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="360"/></Grid.RowDefinitions>
      <Grid ColumnSpacing="12">
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <TextBox x:Name="Field" PlaceholderText="Search" AutomationProperties.Name="Command Palette"/>
        <TextBlock x:Name="Hint" Grid.Column="1" Visibility="Collapsed" VerticalAlignment="Center" Text="Tab to complete"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}" Style="{StaticResource CaptionTextBlockStyle}"/>
      </Grid>
      <ListView x:Name="Results" Grid.Row="1" SelectionMode="Single" IsTabStop="False"/>
      <TextBlock x:Name="Empty" Grid.Row="1" Text="No Results" HorizontalAlignment="Center" VerticalAlignment="Center"
                 Visibility="Collapsed" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
    </Grid>
    """
}
