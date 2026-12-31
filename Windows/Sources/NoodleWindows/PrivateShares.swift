// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import WindowsFoundation
import WinUI

/// Shares files and secrets with a bot privately, as the Mac's sheet does. From the attach menu it starts empty; from a
/// bot's request it has a row for each thing asked for.
@MainActor final class PrivateShareForm {
    private final class Row {
        let kind: LinkShare.Kind
        var name: String
        let element: StackPanel
        var nameBox: TextBox?
        var secretBox: PasswordBox?
        var fileLabel: TextBlock?
        var file: URL?
        init(kind: LinkShare.Kind, name: String, element: StackPanel) { self.kind = kind; self.name = name; self.element = element }
    }

    private let request: LinkShare?
    private let bot: String
    private let pickFiles: (() async -> [URL])?
    private var rows: [Row] = []
    /// The dialog's controls, kept while it is open, as their handlers live only as long as their Swift wrappers.
    private var list: StackPanel?
    private var kept: [Button] = []

    init(bot: String, request: LinkShare?, pickFiles: (() async -> [URL])?) {
        self.bot = bot
        self.request = request
        self.pickFiles = pickFiles
    }

    /// Asks until `share` takes what was filled in, or the person cancels.
    func run(over root: UIElement, share: @MainActor ([(name: String, content: ShareContent)], String?, LinkShare.Expiry) async throws -> Void) async {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                       Title="\(MessageText.escaped("Share Privately with \(bot)"))" PrimaryButtonText="Share" CloseButtonText="Cancel" DefaultButton="Primary">
          <ScrollViewer MaxHeight="520">
            <StackPanel Spacing="12" MinWidth="380">
              <TextBlock x:Name="Reason" TextWrapping="Wrap" IsTextSelectionEnabled="True" Visibility="Collapsed"/>
              <StackPanel x:Name="Items" Spacing="12"/>
              <StackPanel x:Name="Add" Orientation="Horizontal" Spacing="8"/>
              <TextBox x:Name="Note" Header="What it’s for (optional)"/>
              <ComboBox x:Name="Expires" Header="Expires" HorizontalAlignment="Stretch"/>
              <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed"
                         Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            </StackPanel>
          </ScrollViewer>
        </ContentDialog>
        """, over: root)
        list = Xaml.find(dialog, "Items")
        let note: TextBox = Xaml.find(dialog, "Note"), expires: ComboBox = Xaml.find(dialog, "Expires")
        let problem: TextBlock = Xaml.find(dialog, "Problem")
        for expiry in LinkShare.Expiry.allCases { expires.items.append(expiry.title) }
        expires.selectedIndex = Int32(LinkShare.Expiry.allCases.firstIndex(of: .hour) ?? 0)
        if let request {
            note.visibility = .collapsed
            if let reason = request.note {
                let label: TextBlock = Xaml.find(dialog, "Reason")
                label.text = reason
                label.visibility = .visible
            }
            for item in request.items { add(item.kind, name: item.name) }
        } else {
            let buttons: StackPanel = Xaml.find(dialog, "Add")
            buttons.children.append(button("Add File…") { [weak self] in
                guard let self else { return }
                Task { @MainActor in for file in await self.pickFiles?() ?? [] { self.add(.file, name: String(file.lastPathComponent.prefix(80)), file: file) } }
            })
            buttons.children.append(button("Add Secret") { [weak self] in self?.add(.secret, name: "") })
        }
        while await Dialog.show(dialog) == .primary {
            do {
                let chosen = Int(expires.selectedIndex)
                try await share(try contents(), note.text, LinkShare.Expiry.allCases.indices.contains(chosen) ? LinkShare.Expiry.allCases[chosen] : .hour)
                break
            } catch {
                problem.text = error.localizedDescription
                problem.visibility = .visible
            }
        }
        for row in rows { row.secretBox?.password = "" }
    }

    private func contents() throws -> [(name: String, content: ShareContent)] {
        guard !rows.isEmpty else { throw LinkError("Add a file or a secret to share.") }
        return try rows.map { row in
            let name = (row.nameBox?.text ?? row.name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw LinkError("Give every secret a name.") }
            if row.kind == .file {
                guard let file = row.file else { throw LinkError("Choose a file for \(name).") }
                return (name, try .file(at: file))
            }
            guard let secret = row.secretBox?.password, !secret.isEmpty else { throw LinkError("\(name) can’t be empty.") }
            return (name, .secret(secret))
        }
    }

    private func add(_ kind: LinkShare.Kind, name: String, file: URL? = nil) {
        let element = StackPanel()
        element.spacing = 6
        let row = Row(kind: kind, name: name, element: element)
        row.file = file
        if kind == .secret {
            if request == nil {
                let box = TextBox()
                box.header = "Name"
                row.nameBox = box
                element.children.append(box)
            }
            let box = PasswordBox()
            box.header = request == nil ? "Secret" : name
            row.secretBox = box
            element.children.append(box)
        } else {
            let label = TextBlock()
            label.text = name
            label.textWrapping = .wrap
            element.children.append(label)
            if request != nil {
                element.children.append(button("Choose…") { [weak self, row] in
                    guard let self else { return }
                    Task { @MainActor in
                        guard let picked = await self.pickFiles?().first else { return }
                        row.file = picked
                        label.text = "\(name): \(picked.lastPathComponent)"
                    }
                })
            }
        }
        if request == nil {
            element.children.append(button("Remove") { [weak self, row] in
                guard let self, let at = self.rows.firstIndex(where: { $0 === row }) else { return }
                self.rows.remove(at: at)
                self.list?.children.removeAt(UInt32(at))
            })
        }
        rows.append(row)
        list?.children.append(element)
    }

    private func button(_ title: String, _ action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
        kept.append(button)
        return button
    }
}

/// What a message with a private share shows: what it holds or the bot asks for, and when it goes.
@MainActor enum PrivateShareCard {
    static func actions(for share: LinkShare, answer: @escaping @MainActor (LinkShare) -> Void,
                        end: @escaping @MainActor (LinkShare) -> Void) -> [(String, @MainActor () -> Void)] {
        if share.state == .waiting {
            return [("Share…", { answer(share) }), ("Decline", { end(share) })]
        }
        if share.state == .shared || share.isOpen {
            return [("Remove", { end(share) })]
        }
        return []
    }

    static func element(_ share: LinkShare?, answer: @escaping @MainActor (LinkShare) -> Void, end: @escaping @MainActor (LinkShare) -> Void) -> UIElement {
        let card = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                Padding="12" CornerRadius="8" BorderThickness="1" MaxWidth="360" HorizontalAlignment="Left"
                Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}">
          <StackPanel x:Name="Lines" Spacing="6">
            <StackPanel Orientation="Horizontal" Spacing="8">
              <FontIcon Glyph="&#xE72E;" FontSize="14"/>
              <TextBlock x:Name="Title" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            </StackPanel>
          </StackPanel>
        </Grid>
        """) as! Grid
        (Xaml.find(card, "Title") as TextBlock).text = share?.title ?? LinkShare.endedTitle
        guard let share else { return card }
        let lines: StackPanel = Xaml.find(card, "Lines")
        for words in share.items.map(\.name) + [share.expiryText].compactMap({ $0 }) {
            let line = TextBlock()
            line.text = words
            line.textWrapping = .wrap
            lines.children.append(line)
        }
        let actions = actions(for: share, answer: answer, end: end)
        guard !actions.isEmpty else { return card }
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        for (title, action) in actions {
            let button = Button()
            button.content = title
            button.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
            buttons.children.append(button)
        }
        lines.children.append(buttons)
        return card
    }
}
