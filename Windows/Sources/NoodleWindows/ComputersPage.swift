// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import WinUI

/// The person's computers across all their Hubs, including those assigned to no bot.
@MainActor final class ComputersPage {
    let root: ScrollViewer
    var back: (() -> Void)?
    private let hubs: HubSource
    private let desktop: DesktopSource?
    private let rows: StackPanel
    private var loading = Set<ObjectIdentifier>()
    private var failures: [ObjectIdentifier: String] = [:]
    private var displayed: [Section] = []

    private struct Section: Equatable {
        let id: ObjectIdentifier
        let name: String
        let computers: [LinkComputer]
        let assignments: [UUID: AssignedBots]
        let status: String?
        let actions: [String?]
        let pins: [LibraryListing: Bool]
    }

    init(hubs: HubSource, desktop: DesktopSource? = nil) {
        self.hubs = hubs
        self.desktop = desktop
        root = Xaml.page("""
        <Grid ColumnSpacing="12">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Button x:Name="Back" AutomationProperties.Name="Back to conversations" ToolTipService.ToolTip="Back to conversations">
            <FontIcon Glyph="&#xE72B;" FontSize="16"/>
          </Button>
          <TextBlock Grid.Column="1" Text="Computers" Style="{StaticResource TitleTextBlockStyle}"/>
          <Button x:Name="Refresh" Grid.Column="2" Content="Refresh"/>
        </Grid>
        <StackPanel x:Name="Rows" Spacing="8"/>
        """, spacing: 16)
        rows = Xaml.find(root, "Rows")
        Xaml.onClick(root, "Back") { [weak self] _, _ in MainActor.assumeIsolated { self?.back?() } }
        Xaml.onClick(root, "Refresh") { [weak self] _, _ in MainActor.assumeIsolated { self?.reload() } }
    }

    func reload() { refresh(reload: true) }

    func refresh(reload: Bool = false) {
        let available = hubs.computerHubs
        for chats in available where reload || !displayed.contains(where: { $0.id == chats.id }) {
            guard loading.insert(chats.id).inserted else { continue }
            failures[chats.id] = nil
            Task { [weak self] in
                do { try await chats.loadComputers() } catch { self?.failures[chats.id] = error.localizedDescription }
                self?.loading.remove(chats.id)
                self?.refresh()
            }
        }
        let space = desktop?.shownSpace
        let sections = available.map { chats in
            var pins: [LibraryListing: Bool] = [:]
            if let space, let pinned = space.pins {
                for item in space.library where item.kind == .computer && item.hub == chats.spaceKey {
                    pins[item] = pinned.contains(item.sidebarID)
                }
            }
            let status = loading.contains(chats.id) ? "Loading…" : failures[chats.id] ?? chats.error
            return Section(id: chats.id, name: chats.hubName, computers: chats.computers,
                           assignments: chats.assignments(.computer), status: status,
                           actions: chats.computers.map { ComputerWindow.action(for: $0, status: chats.pairing.status) }, pins: pins)
        }
        guard sections != displayed || rows.children.size == 0 else { return }
        displayed = sections
        rows.children.clear()
        if sections.isEmpty { rows.children.append(MessageText.plain(hubs.hasHubs ? "No computers available." : "No Hubs joined.")) }
        for (chats, section) in zip(available, sections) {
            let heading = TextBlock()
            heading.text = section.name
            heading.fontSize = 20
            rows.children.append(heading)
            if let status = section.status { rows.children.append(MessageText.plain(status)) }
            else if section.computers.isEmpty { rows.children.append(MessageText.plain("No computers on this Hub.")) }
            for (computer, action) in zip(section.computers, section.actions) {
                let card = Xaml.load("""
                <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="16,12" ColumnSpacing="14" CornerRadius="8"
                      Background="{ThemeResource CardBackgroundFillColorDefaultBrush}">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <FontIcon Glyph="&#xE7F4;" FontSize="22"/>
                  <Grid x:Name="Body" Grid.Column="1"/>
                  <Button x:Name="Pin" Grid.Column="2" VerticalAlignment="Center" Visibility="Collapsed"/>
                  <Button x:Name="Open" Grid.Column="3" VerticalAlignment="Center" Visibility="Collapsed"/>
                </Grid>
                """) as! Grid
                let content = Xaml.load("""
                <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                            xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="3">
                    <TextBlock x:Name="Name" TextTrimming="CharacterEllipsis" Style="{StaticResource BodyStrongTextBlockStyle}"/>
                    <TextBlock x:Name="Detail" TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
                </StackPanel>
                """) as! StackPanel
                let title: TextBlock = Xaml.find(content, "Name")
                title.text = computer.name
                let detail: TextBlock = Xaml.find(content, "Detail")
                detail.text = [computer.kind, computer.state, computer.description]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                let body: Grid = Xaml.find(card, "Body")
                if let assigned = section.assignments[computer.id] {
                    try? AutomationProperties.setName(detail, assigned.label(detail.text))
                    body.children.append(assigned.row(content))
                } else {
                    body.children.append(content)
                }
                if let (item, pinned) = section.pins.first(where: { $0.key.id == computer.id }), let desktop {
                    let pin: Button = Xaml.find(card, "Pin")
                    let label = pinned ? "Unpin" : "Pin"
                    pin.content = label
                    pin.visibility = .visible
                    try? AutomationProperties.setName(pin, label + " " + computer.name)
                    pin.click.addHandler { [weak self] _, _ in
                        Task { @MainActor in
                            guard let self else { return }
                            do { try await desktop.setPinned(!pinned, item.sidebarID) }
                            catch { await Dialog.tell("Couldn’t change pin", error.localizedDescription, over: self.root) }
                        }
                    }
                }
                if let action {
                    let button: Button = Xaml.find(card, "Open")
                    button.content = action
                    button.visibility = .visible
                    button.click.addHandler { _, _ in
                        MainActor.assumeIsolated {
                            ComputerWindow.show(on: chats, computer: computer.id, title: computer.name)
                        }
                    }
                }
                rows.children.append(card)
            }
        }
    }
}
