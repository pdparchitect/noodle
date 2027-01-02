// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import NoodleCore
import Observation
import WindowsFoundation
import WinUI

/// This PC's toggle stays in place while the listener starts and devices join or leave.
@MainActor final class DesktopHubSection {
    let root: StackPanel
    private let host: DesktopHub
    private let owner: HubUser
    private let over: UIElement
    private let showLink: (LinkInvitation) async -> Void
    private let toggle: ToggleSwitch
    private let status: TextBlock
    private let actions: Grid
    private let devices: StackPanel
    private var updating = false

    init(runtime: LocalRuntime, over: UIElement, showLink: @escaping (LinkInvitation) async -> Void) {
        host = runtime.desktopHub
        owner = runtime.owner
        self.over = over
        self.showLink = showLink
        root = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="4">
          <Grid x:Name="Actions" Margin="0,8,0,8" ColumnSpacing="8">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Button x:Name="Manage" Content="Connection settings…"/>
            <Button x:Name="Pair" Grid.Column="1" Content="Add Device…" Style="{StaticResource AccentButtonStyle}"/>
          </Grid>
          <StackPanel x:Name="Devices" Spacing="4"/>
        </StackPanel>
        """) as! StackPanel
        // The switch alone, flush with the other rows' buttons, as the Mac shows one. Its template keeps 12 px after
        // the switch for On and Off, which it does not show here.
        toggle = Xaml.load("""
        <ToggleSwitch xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" OnContent="" OffContent="" MinWidth="0"
                      Margin="0,0,-12,0" HorizontalAlignment="Right" AutomationProperties.Name="Let my devices reach this PC"/>
        """) as! ToggleSwitch
        let card = SettingsPage.card("Let my devices reach this PC", icon: "E7F4", control: toggle)
        root.children.insertAt(0, card)
        status = Xaml.find(card, "Detail")
        status.visibility = .visible
        actions = Xaml.find(root, "Actions")
        devices = Xaml.find(root, "Devices")
        toggle.toggled.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, !self.updating else { return }
                self.host.setEnabled(self.toggle.isOn)
            }
        }
        Xaml.onClick(root, "Pair") { [weak self] _, _ in
            Task { @MainActor in await self?.pair() }
        }
        Xaml.onClick(root, "Manage") { [weak self] _, _ in
            Task { @MainActor in await self?.manage() }
        }
        draw()
    }

    private func draw() {
        updating = true
        defer { updating = false }
        withObservationTracking {
            let service = host.link
            toggle.isOn = service != nil
            toggle.isEnabled = host.allowed
            actions.visibility = .collapsed
            devices.children.clear()
            guard let service else {
                status.text = host.allowed ? "Pair your phone or another computer to use the bots here while Noodle is open and this PC is awake." : Organisation.managedText
                return
            }
            switch service.state {
            case .starting, .stopped:
                status.text = "Starting…"
            case .failed(let reason):
                status.text = "Couldn’t start hosting. \(reason) Turn this off and on to retry."
            case .listening(let port):
                let listening = service.shortPortNotice ?? "\(service.hubName) is listening on UDP port \(port)."
                status.text = "\(listening) Keep Noodle open and this PC awake."
                actions.visibility = .visible
            }
            for device in host.access.devices { devices.children.append(row(device, on: service)) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.draw() }
        }
    }

    private func row(_ device: HubDevice, on service: HubLinkService) -> Grid {
        let seen: String
        if service.isConnected(device) { seen = "Connected" }
        else if let last = device.lastSeen { seen = "Last seen " + last.formatted(.relative(presentation: .named)) }
        else { seen = "Joined " + device.paired.formatted(.relative(presentation: .named)) }
        let remove = Button()
        remove.content = "Remove"
        try? AutomationProperties.setName(remove, "Remove " + device.name)
        remove.click.addHandler { [weak self] _, _ in
            Task { @MainActor in
                guard let self, await Dialog.ask("Remove \(device.name)?", "This device will need a new invitation to reach this PC.",
                                                 confirm: "Remove", over: self.over) == .primary else { return }
                self.host.access.remove(device)
            }
        }
        return SettingsPage.card(device.name, seen, icon: "E8EA", control: remove)
    }

    private func pair() async {
        guard let link = host.link, case .listening = link.state else { return }
        guard !link.endpoints.isEmpty else {
            return await Dialog.tell("No address available", "Connect to a network or add a remote address in Connection settings.", over: over)
        }
        do { try await showLink(link.invite(owner)) }
        catch { await Dialog.tell("Couldn’t create invitation", error.localizedDescription, over: over) }
    }

    private func manage() async {
        guard let link = host.link, case .listening(let port) = link.state else { return }
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Connection settings"
                       PrimaryButtonText="Save" CloseButtonText="Cancel" DefaultButton="Primary">
          <StackPanel Spacing="16" MinWidth="320">
            <TextBox x:Name="HubName" Header="Name on paired devices"/>
            <ComboBox x:Name="Limit" Header="Largest file" HorizontalAlignment="Stretch"/>
            <StackPanel Spacing="4">
              <TextBlock Text="Addresses" Style="{StaticResource BodyStrongTextBlockStyle}"/>
              <TextBlock x:Name="Endpoints" TextWrapping="Wrap" IsTextSelectionEnabled="True"/>
              <TextBlock x:Name="PortNotice" TextWrapping="Wrap" Visibility="Collapsed"/>
            </StackPanel>
            <TextBox x:Name="Address" Header="Remote address (optional)"/>
            <TextBlock Text="Use an address that already reaches this PC. Noodle won’t open a port on your router."
                       TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"/>
          </StackPanel>
        </ContentDialog>
        """, over: over)
        let name: TextBox = Xaml.find(dialog, "HubName"), address: TextBox = Xaml.find(dialog, "Address")
        let limit: ComboBox = Xaml.find(dialog, "Limit")
        name.placeholderText = link.macName
        name.text = link.customName
        address.placeholderText = "example.com:\(port)"
        address.text = link.manualAddress
        (Xaml.find(dialog, "Endpoints") as TextBlock).text = link.endpoints.map(\.description).joined(separator: "\n")
        if let notice = link.portNotice {
            let shown: TextBlock = Xaml.find(dialog, "PortNotice")
            shown.text = notice
            shown.visibility = .visible
        }
        let choices = link.uploadLimitChoices
        for bytes in choices { limit.items.append("\(bytes / 1_000_000) MB") }
        limit.selectedIndex = Int32(choices.firstIndex(of: link.uploadLimit) ?? 0)
        guard await Dialog.show(dialog) == .primary, host.link === link else { return }
        let value = address.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty, LinkEndpoint(text: value, defaultPort: port) == nil {
            return await Dialog.tell("Check the remote address", "Enter a host name or IP address with an optional port.", over: over)
        }
        link.customName = name.text.trimmingCharacters(in: .whitespacesAndNewlines)
        link.manualAddress = value
        if choices.indices.contains(Int(limit.selectedIndex)) { link.uploadLimit = choices[Int(limit.selectedIndex)] }
    }
}
