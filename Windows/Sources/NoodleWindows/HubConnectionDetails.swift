// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import WindowsFoundation
import WinUI

/// How this PC reaches a Hub, or why it can't: the likely reason, what to try, then each attempt. The words are
/// shared code's, but for the few that differ on a PC.
@MainActor enum HubConnectionDetails {
    static func show(_ history: HubRouteHistory, endpoints: [LinkEndpoint], isConnected: Bool, over root: UIElement) async {
        let device = HubTroubleshooting.Device.thisPC(reaching: endpoints)
        let reason = HubTroubleshooting.reason(for: history.attempts, isConnected: isConnected, isOnline: device.isOnline)
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Connection Details"
                       PrimaryButtonText="Copy Report" CloseButtonText="Done" DefaultButton="Close"/>
        """, over: root)
        dialog.content = panel(history.attempts, reason: reason, advice: isConnected ? [] : advice(for: endpoints, on: device))
        // Labels in place of addresses, so it can go into a public issue.
        if await Dialog.show(dialog) == .primary { Clipboard.copy(history.report(app: "Noodle \(Updater.installedVersion ?? "Development") for Windows", reason: reason)) }
    }

    /// The latest attempt first. Addresses show only here, never in the report.
    static func panel(_ attempts: [HubRouteHistory.Attempt], reason: String, advice: [String]) -> FrameworkElement {
        let panel = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="12" MinWidth="280" MaxWidth="460">
          <TextBlock TextWrapping="Wrap" Style="{StaticResource BodyStrongTextBlockStyle}" Text="\(MessageText.escaped(reason))"/>
          <TextBlock x:Name="Advice" TextWrapping="Wrap" Visibility="Collapsed"/>
          <TextBlock x:Name="Heading" Style="{StaticResource BodyStrongTextBlockStyle}" Text="Latest attempts" Visibility="Collapsed"/>
          <ScrollViewer MaxHeight="280"><StackPanel x:Name="Attempts" Spacing="8" Padding="0,0,16,0"/></ScrollViewer>
        </StackPanel>
        """) as! StackPanel
        if !advice.isEmpty {
            let text: TextBlock = Xaml.find(panel, "Advice")
            text.text = advice.map { "• " + $0 }.joined(separator: "\n")
            text.visibility = .visible
        }
        guard !attempts.isEmpty else { return panel }
        (Xaml.find(panel, "Heading") as TextBlock).visibility = .visible
        let list: StackPanel = Xaml.find(panel, "Attempts")
        for attempt in attempts.suffix(20).reversed() {
            let row = TextBlock()
            row.textWrapping = .wrap
            row.isTextSelectionEnabled = true
            row.text = line(attempt)
            list.children.append(row)
        }
        return panel
    }

    /// Such as "14:20:05 · Home network · No answer after 5 s", then the address and what this PC was connected with.
    static func line(_ attempt: HubRouteHistory.Attempt) -> String {
        let time = attempt.started.formatted(date: .omitted, time: .standard)
        return "\(time) · \(attempt.endpoint.way) · \(attempt.outcome)\n\(attempt.endpoint.host) · \(attempt.network.title)"
    }

    /// What HubTroubleshooting suggests, in words for a PC.
    static func advice(for endpoints: [LinkEndpoint], on device: HubTroubleshooting.Device) -> [String] {
        HubTroubleshooting.advice(for: endpoints, on: device).map { advice in
            switch advice {
            case .goOnline: "This PC is offline. Connect it to a network."
            case .allowLocalNetwork: "Let Noodle through Windows Firewall on this network."
            case .joinSameWiFi: "Make sure this PC is on the same network as the computer your Hub runs on."
            case .connectTailscale: "Away from that network? Connect Tailscale."
            case .wakeHubMac: "Make sure the computer your Hub runs on is awake and its Hub is running."
            case .tryAgain: "Your Hub answers now. Try again."
            }
        }
    }
}

extension HubTroubleshooting.Device {
    /// This PC as it is connected now. It counts as offline only without a way out and without an address of its own:
    /// a wrong reason costs more time than none. A Hub that runs on it needs no network.
    static func thisPC(reaching endpoints: [LinkEndpoint], kind: HubRouteHistory.Network = HubNetworkMonitor.path().kind,
                       interfaces: [LinkInterfaceAddress] = LinkInterfaceAddress.system()) -> Self {
        let isHere = endpoints.contains(where: \.isThisComputer)
        // Windows gives itself the 169.254 and fe80 ones when no network does.
        let hasAddress = interfaces.contains { !$0.isLoopback && !$0.address.hasPrefix("169.254.") && !$0.address.lowercased().hasPrefix("fe80:") }
        return Self(isOnline: isHere || hasAddress || kind != .unknown, isOnWiFi: kind == .wifi,
                    isOnTailnet: HubTroubleshooting.isOnTailnet(interfaces), isLocalNetworkDenied: false)
    }
}
