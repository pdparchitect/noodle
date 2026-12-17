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
          <Grid Padding="16,14" ColumnSpacing="16" CornerRadius="8"
                Background="{ThemeResource CardBackgroundFillColorDefaultBrush}"
                BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}" BorderThickness="1">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <StackPanel VerticalAlignment="Center" Spacing="4">
              <TextBlock Text="Let my devices reach this PC" TextWrapping="Wrap" Style="{StaticResource BodyStrongTextBlockStyle}"/>
              <TextBlock x:Name="Status" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </StackPanel>
            <ToggleSwitch x:Name="Hosting" Grid.Column="1" VerticalAlignment="Center"
                          AutomationProperties.Name="Let my devices reach this PC"/>
          </Grid>
          <Grid x:Name="Actions" Margin="0,8,0,8" ColumnSpacing="8">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Button x:Name="Manage" Content="Connection settings…"/>
            <Button x:Name="Pair" Grid.Column="1" Content="Add Device…" Style="{StaticResource AccentButtonStyle}"/>
          </Grid>
          <StackPanel x:Name="Devices" Spacing="4"/>
        </StackPanel>
        """) as! StackPanel
        toggle = Xaml.find(root, "Hosting")
        actions = Xaml.find(root, "Actions")
        status = Xaml.find(root, "Status")
        devices = Xaml.find(root, "Devices")
        toggle.toggled.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, !self.updating else { return }
                self.host.setEnabled(self.toggle.isOn)
            }
        }
        (Xaml.find(root, "Pair") as Button).click.addHandler { [weak self] _, _ in
            Task { @MainActor in await self?.pair() }
        }
        (Xaml.find(root, "Manage") as Button).click.addHandler { [weak self] _, _ in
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
                status.text = "\(service.hubName) is listening on UDP port \(port). Keep Noodle open and this PC awake."
                actions.visibility = .visible
            }
            for device in host.access.devices { devices.children.append(row(device, on: service)) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.draw() }
        }
    }

    private func row(_ device: HubDevice, on service: HubLinkService) -> Grid {
        let row = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="16,12" ColumnSpacing="16" CornerRadius="8"
              Background="{ThemeResource CardBackgroundFillColorDefaultBrush}">
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <StackPanel Spacing="2">
            <TextBlock x:Name="DeviceName" TextWrapping="Wrap"/>
            <TextBlock x:Name="Seen" Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </StackPanel>
          <Button x:Name="RemoveDevice" Grid.Column="1" Content="Remove" VerticalAlignment="Center"/>
        </Grid>
        """) as! Grid
        (Xaml.find(row, "DeviceName") as TextBlock).text = device.name
        let seen: TextBlock = Xaml.find(row, "Seen")
        if service.isConnected(device) { seen.text = "Connected" }
        else if let last = device.lastSeen { seen.text = "Last seen " + last.formatted(.relative(presentation: .named)) }
        else { seen.text = "Joined " + device.paired.formatted(.relative(presentation: .named)) }
        let remove: Button = Xaml.find(row, "RemoveDevice")
        try? AutomationProperties.setName(remove, "Remove " + device.name)
        remove.click.addHandler { [weak self] _, _ in
            Task { @MainActor in
                guard let self, await Dialog.ask("Remove \(device.name)?", "This device will need a new invitation to reach this PC.",
                                                 confirm: "Remove", over: self.over) == .primary else { return }
                self.host.access.remove(device)
            }
        }
        return row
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
