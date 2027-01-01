// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import HubClient
import HubCore
import NoodleCore
import WindowsFoundation
import WinUI

/// A connection's name belongs only to the owner's view, never to a chat message.
struct ShownToolRequest: Equatable {
    let request: LinkToolRequest
    let canAnswer: Bool
    let ownerName: String?

    var pending: Bool { request.state == .waiting && request.expiresAt > Date() && canAnswer }

    var title: String { pending ? "Wants to Use \(request.name)" : request.name }

    func status(connectionName: String? = nil) -> String? {
        switch request.state {
        case .waiting:
            guard request.expiresAt > Date() else { return "Not connected" }
            if pending { return nil }
            if let ownerName, !ownerName.isEmpty { return "Waiting for \(ownerName)" }
            return "Waiting for the owner"
        case .connected:
            if canAnswer, let connectionName, !connectionName.isEmpty { return "Connected with \(connectionName)" }
            return "Connected"
        case .declined, .withdrawn, .expired:
            return "Not connected"
        }
    }
}

extension LinkToolRequest {
    init(_ request: ToolRequest) {
        self.init(id: request.id, botID: request.botID, conversationID: request.conversationID,
                  catalogueID: request.catalogueID, name: request.name, summary: request.summary,
                  iconName: request.iconName, reason: request.reason, createdAt: request.createdAt,
                  expiresAt: request.expiresAt, state: .init(rawValue: request.state.rawValue) ?? .expired)
    }
}

extension ShownToolRequest {
    init(_ request: LinkToolRequest, bots: [LinkBot]) {
        let bot = bots.first { $0.id == request.botID }
        self.init(request: request, canAnswer: bot != nil && bot?.owner == nil && bot?.archivedAt == nil, ownerName: bot?.owner)
    }
}

@MainActor protocol ToolRequestHost: ToolActions {
    func options(for request: LinkToolRequest) async throws -> LinkToolRequestOptions
    func answer(_ request: LinkToolRequest, connection: UUID?) async throws
}

extension LocalRuntime: ToolRequestHost {
    func options(for request: LinkToolRequest) async throws -> LinkToolRequestOptions {
        try hub.toolRequestOptions(botID: request.botID, requestID: request.id, for: owner)
    }

    func answer(_ request: LinkToolRequest, connection: UUID?) async throws {
        try hub.answerToolRequest(botID: request.botID, requestID: request.id, connectionID: connection, for: owner)
    }
}

extension HubChats: ToolRequestHost {
    func options(for request: LinkToolRequest) async throws -> LinkToolRequestOptions {
        let response = try await pairing.request(.toolRequestOptions(botID: request.botID, requestID: request.id))
        guard case .toolRequestOptions(let options) = response else { throw LinkError("Tool choices are unavailable.") }
        return options
    }

    func answer(_ request: LinkToolRequest, connection: UUID?) async throws {
        let response = try await pairing.request(.answerToolRequest(botID: request.botID, requestID: request.id, connectionID: connection))
        guard case .done = response else { throw LinkError("The Hub did not confirm the choice.") }
    }
}

@MainActor enum ToolRequestCard {
    static func element(_ shown: ShownToolRequest, host: (any ToolRequestHost)?, root: Grid) -> UIElement {
        let request = shown.request
        let pending = shown.pending
        let ink = pending ? #" Foreground="{ThemeResource PendingRequestBrush}""# : ""
        let stroke = pending ? "PendingRequestBrush" : "CardStrokeColorDefaultBrush"
        let icon: String
        if let tool = ToolCatalog.entries.first(where: { $0.id == request.catalogueID }),
           let url = iconFile(tool.iconName) {
            icon = #"<Image Width="20" Height="20" Source="\#(MessageText.escaped(url.absoluteString))"/>"#
        } else {
            icon = #"<FontIcon Glyph="&#xE774;" FontSize="16"/>"#
        }
        let card = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
              MaxWidth="360" HorizontalAlignment="Left">
          \(pending ? PendingRequestColor.resources : "")
          <Border Padding="12" CornerRadius="8" BorderThickness="1" BorderBrush="{ThemeResource \(stroke)}"
                  Background="{ThemeResource SolidBackgroundFillColorBaseBrush}">
            <StackPanel Spacing="6">
              <Grid ColumnSpacing="8">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                \(icon)
                <TextBlock x:Name="Title" Grid.Column="1" Style="{StaticResource BodyStrongTextBlockStyle}" TextWrapping="Wrap"\(ink)/>
              </Grid>
              <TextBlock x:Name="Reason" TextWrapping="Wrap" Visibility="\(pending ? "Visible" : "Collapsed")"/>
              <TextBlock x:Name="Detail" TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              <StackPanel x:Name="Actions" Orientation="Horizontal" Spacing="8" Visibility="\(pending ? "Visible" : "Collapsed")">
                <Button x:Name="Connect" Content="Connect" Style="{StaticResource AccentButtonStyle}"/>
                <Button x:Name="Decline" Content="Not Now"/>
              </StackPanel>
            </StackPanel>
          </Border>
        </Grid>
        """) as! Grid
        (Xaml.find(card, "Title") as TextBlock).text = shown.title
        let detail: TextBlock = Xaml.find(card, "Detail")
        detail.text = shown.status() ?? request.summary
        guard let host, shown.canAnswer else { return card }
        if request.state == .connected {
            Task {
                if let name = try? await host.options(for: request).connectionName {
                    detail.text = shown.status(connectionName: name) ?? "Connected"
                }
            }
        }
        guard pending else { return card }
        (Xaml.find(card, "Reason") as TextBlock).text = request.reason
        var busy = false
        let connect: Button = Xaml.find(card, "Connect")
        let decline: Button = Xaml.find(card, "Decline")
        let perform: @MainActor (@escaping @MainActor () async throws -> Void) -> Void = { [weak root] work in
            Task { @MainActor in
                guard let root, !busy else { return }
                busy = true
                defer { busy = false }
                do { try await work() }
                catch { await Dialog.tell("That didn’t work", error.localizedDescription, over: root) }
            }
        }
        decline.click.addHandler { _, _ in
            MainActor.assumeIsolated { perform { try await host.answer(request, connection: nil) } }
        }
        connect.click.addHandler { [weak root] sender, _ in
            MainActor.assumeIsolated {
                guard let connect = sender as? Button, let root else { return }
                perform {
                    guard shown.pending else { throw LinkError("This tool request has expired.") }
                    let options = try await host.options(for: request)
                    let add: @MainActor () async throws -> Void = { [weak root] in
                        guard let root else { return }
                        guard let preset = options.preset else {
                            await Dialog.tell(request.name, options.setupHint ?? "Set up this tool in Settings.", over: root)
                            return
                        }
                        guard preset.id == request.catalogueID else { throw LinkError("This tool is no longer available.") }
                        try await host.loadConnections()
                        let draft = newAccount(preset, existing: host.connections.map { $0.draft.name })
                        try await ToolRequestCard.connect(request, draft: draft, host: host) { saved in
                            await WorkViews(hubs: nil, root: root).signIn(saved, on: host)
                        }
                    }
                    if options.choices.isEmpty { return try await add() }
                    let menu = MenuFlyout()
                    for choice in options.choices {
                        let item = MenuFlyoutItem()
                        item.text = choice.name
                        item.click.addHandler { _, _ in
                            MainActor.assumeIsolated { perform { try await host.answer(request, connection: choice.id) } }
                        }
                        menu.items.append(item)
                    }
                    menu.items.append(MenuFlyoutSeparator())
                    let another = MenuFlyoutItem()
                    another.text = "Connect Another Account…"
                    another.click.addHandler { _, _ in MainActor.assumeIsolated { perform(add) } }
                    menu.items.append(another)
                    try menu.showAt(connect)
                }
            }
        }
        return card
    }

    /// The task belongs to the sign-in dialog and continues if the transcript replaces its row.
    static func connect(_ request: LinkToolRequest, draft: LinkConnectionDraft, host: any ToolRequestHost,
                        signIn: @MainActor (LinkConnection) async -> Bool) async throws {
        guard !host.connections.contains(where: { $0.id == draft.id }) else {
            throw LinkError("Choose a new account.")
        }
        let saved = try await host.saveConnection(draft)
        guard saved.id == draft.id else { throw LinkError("The account changed. Choose it again.") }
        guard await signIn(saved) else {
            try await host.loadConnections()
            if let current = host.connections.first(where: { $0.id == saved.id }),
               current.draft == saved.draft, current.botIDs.isEmpty, !current.signedIn {
                try await host.deleteConnection(current)
            }
            return
        }
        try await host.answer(request, connection: saved.id)
    }

    static func newAccount(_ preset: LinkToolPreset, existing: [String]) -> LinkConnectionDraft {
        var draft = LinkConnectionDraft(preset: preset)
        var number = 2
        while existing.contains(where: { $0.caseInsensitiveCompare(draft.name) == .orderedSame }) {
            draft.name = "\(preset.name) \(number)"
            number += 1
        }
        return draft
    }

    private static func iconFile(_ name: String) -> URL? {
        let folder = URL(fileURLWithPath: Updater.programPath).deletingLastPathComponent()
            .appendingPathComponent("ToolIcons")
        return ["png", "ico", "jpg"].map { folder.appendingPathComponent(name + "." + $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
