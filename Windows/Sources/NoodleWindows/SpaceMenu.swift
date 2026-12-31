// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import WindowsFoundation
import WinUI

/// The picker, the sidebar's More menu and each conversation's Spaces menu.
@MainActor final class SpaceMenu {
    private let desktop: DesktopSource
    private let edits: SpaceEdits
    private var list: SpaceList { edits.list }
    private let root: Grid
    private let picker = MenuFlyout()
    private let pickerKey = "sidebarSpacePicker"
    private var showsPicker: Bool { desktop.defaults.bool(forKey: pickerKey) }

    init(desktop: DesktopSource, edits: SpaceEdits, root: Grid) {
        self.desktop = desktop
        self.edits = edits
        self.root = root
        let button: Button = Xaml.find(root, "SpacePicker")
        button.flyout = picker
        picker.opening.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.picker.items.clear()
                self.fill { self.picker.items.append($0) }
            }
        }
    }

    func refresh(_ spaces: Spaces, alwaysShow: Bool = false) {
        let button: Button = Xaml.find(root, "SpacePicker")
        let choices = spaces.choices
        button.visibility = choices.count > 1 && (alwaysShow || showsPicker) ? .visible : .collapsed
        let title = choices.first { $0.choice == spaces.shown }?.title ?? "All"
        (Xaml.find(root, "SpaceTitle") as TextBlock).text = title
        try? AutomationProperties.setName(button, "Space, " + title)
    }

    func submenu(for id: String? = nil) -> MenuFlyoutSubItem {
        let menu = MenuFlyoutSubItem()
        menu.text = "Spaces"
        fill(for: id) { menu.items.append($0) }
        if id == nil {
            let toggle = ToggleMenuFlyoutItem()
            toggle.text = "Show Space Picker"
            toggle.isChecked = showsPicker
            toggle.click.addHandler { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.desktop.defaults.set(!self.showsPicker, forKey: self.pickerKey)
                    self.desktop.defaults.synchronize()
                    self.desktop.changed?()
                }
            }
            menu.items.append(MenuFlyoutSeparator())
            menu.items.append(toggle)
        }
        return menu
    }

    private func fill(for id: String? = nil, append: (MenuFlyoutItemBase) -> Void) {
        let current = desktop.shownSpace
        let choices = current.spaces.choices
        let member = id.flatMap { current.member($0) }
        if let id, let member {
            for space in list.spaces {
                let held = current.held(id, in: space)
                let item = ToggleMenuFlyoutItem()
                item.text = space.name
                item.isChecked = held != nil
                item.click.addHandler { [weak self] _, _ in
                    Task { @MainActor in
                        guard let self else { return }
                        do {
                            try await self.edits.edit { try $0.setMember(held == nil, held ?? member, of: space.id) }
                            self.desktop.changed?()
                        } catch { await self.problem(error) }
                    }
                }
                append(item)
            }
            if !list.spaces.isEmpty { append(MenuFlyoutSeparator()) }
        } else if id == nil, choices.count > 1 {
            for (index, entry) in choices.enumerated() {
                if entry.choice == list.spaces.first.map({ .custom($0.id) }) { append(MenuFlyoutSeparator()) }
                let item = RadioMenuFlyoutItem()
                item.groupName = "Space"
                item.text = entry.title
                item.isChecked = entry.choice == current.spaces.shown
                if index < 9 { item.keyboardAcceleratorTextOverride = "Ctrl+\(index + 1)" }
                item.click.addHandler { [weak self] _, _ in Task { @MainActor in self?.desktop.choose(entry.choice) } }
                append(item)
            }
            append(MenuFlyoutSeparator())
        }
        let create = MenuFlyoutItem()
        create.text = "New Space…"
        create.isEnabled = id == nil || member != nil
        create.click.addHandler { [weak self] _, _ in Task { @MainActor in await self?.create(adding: member) } }
        append(create)
        if id == nil, !list.spaces.isEmpty || current.hubs.count > 1 {
            let edit = MenuFlyoutItem()
            edit.text = "Edit Spaces…"
            edit.click.addHandler { [weak self] _, _ in Task { @MainActor in await self?.edit() } }
            append(edit)
        }
    }

    private func problem(_ error: Swift.Error) async {
        await Dialog.tell("Couldn’t Save Spaces", error.localizedDescription, over: root)
    }

    private func name(_ existing: String? = nil) async -> String? {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                       Title="\(existing == nil ? "New Space" : "Rename Space")" PrimaryButtonText="\(existing == nil ? "Create" : "Save")"
                       CloseButtonText="Cancel" DefaultButton="Primary">
          <TextBox x:Name="Name" Header="Name" Width="300"/>
        </ContentDialog>
        """, over: root)
        let field: TextBox = Xaml.find(dialog, "Name")
        field.text = existing ?? ""
        dialog.isPrimaryButtonEnabled = existing != nil
        field.textChanged.addHandler { [weak dialog, weak field] _, _ in
            dialog?.isPrimaryButtonEnabled = field?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        guard await Dialog.show(dialog) == .primary else { return nil }
        let value = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func create(adding member: CustomSpace.Member?) async {
        guard let name = await name() else { return }
        do {
            let space = try await edits.edit { list in
                let space = try list.add(named: name)
                if let member { try list.setMember(true, member, of: space.id) }
                return space
            }
            desktop.choose(.custom(space.id))
        } catch { await problem(error) }
    }

    /// As in Harness Profiles, close the editor before asking a question and then reopen it.
    private func edit() async {
        while true {
            let hubs = desktop.shownSpace.spaces.choices.filter { if case .hub = $0.choice { true } else { false } }
            guard hubs.count > 1 || !list.spaces.isEmpty else { return }
            let dialog = Dialog.load("""
            <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                           xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                           Title="Edit Spaces" CloseButtonText="Done">
              <ScrollViewer MaxHeight="380"><StackPanel x:Name="Rows" Width="340" Spacing="8"/></ScrollViewer>
            </ContentDialog>
            """, over: root)
            let rows: StackPanel = Xaml.find(dialog, "Rows")
            var next: (@MainActor () async throws -> Void)?
            func row(_ title: String, index: Int, count: Int, custom: CustomSpace? = nil, move: @escaping @MainActor (Int) async throws -> Void) {
                let grid = Xaml.load("""
                <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="8">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <TextBlock x:Name="Title" VerticalAlignment="Center" TextWrapping="Wrap"/>
                  <StackPanel Grid.Column="1" x:Name="Actions" Orientation="Horizontal" Spacing="4"/>
                </Grid>
                """) as! Grid
                (Xaml.find(grid, "Title") as TextBlock).text = title
                let actions: StackPanel = Xaml.find(grid, "Actions")
                func button(_ label: String, _ help: String, enabled: Bool = true, run: @escaping @MainActor () async throws -> Void) {
                    let button = Button()
                    button.content = label
                    button.isEnabled = enabled
                    try? AutomationProperties.setName(button, help + ", " + title)
                    try? ToolTipService.setToolTip(button, help)
                    button.click.addHandler { [weak dialog] _, _ in
                        MainActor.assumeIsolated {
                            next = run
                            try? dialog?.hide()
                        }
                    }
                    actions.children.append(button)
                }
                button("↑", "Move up", enabled: index > 0) { try await move(-1) }
                button("↓", "Move down", enabled: index + 1 < count) { try await move(1) }
                if let custom {
                    button("✎", "Rename") { [self] in
                        if let name = await name(custom.name) { try await edits.edit { try $0.rename(custom.id, to: name) } }
                    }
                    button("×", "Delete") { [self] in
                        guard await Dialog.ask("Delete “\(custom.name)”?", "Only the space is deleted. Its bots and groups stay in All.",
                                               confirm: "Delete", over: root) == .primary else { return }
                        try await edits.edit { try $0.delete(custom.id) }
                        if desktop.shownSpace.spaces.shown == .all { desktop.choose(.all) }
                    }
                }
                rows.children.append(grid)
            }
            if hubs.count > 1 {
                for (index, entry) in hubs.enumerated() {
                    guard case .hub(let key) = entry.choice else { continue }
                    row(entry.title, index: index, count: hubs.count) { [desktop] in desktop.moveHub(key, by: $0) }
                }
            }
            for (index, space) in list.spaces.enumerated() {
                row(space.name, index: index, count: list.spaces.count, custom: space) { [edits] step in
                    try await edits.edit { list in
                        guard let at = list.spaces.firstIndex(where: { $0.id == space.id }),
                              list.spaces.indices.contains(at + step) else { return }
                        try list.move(fromOffsets: IndexSet(integer: at), toOffset: at + (step > 0 ? 2 : -1))
                    }
                }
            }
            _ = await Dialog.show(dialog)
            guard let next else { return }
            do { try await next(); desktop.changed?() } catch { await problem(error) }
        }
    }
}
