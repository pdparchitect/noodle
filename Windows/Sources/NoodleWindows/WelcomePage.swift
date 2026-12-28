// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleBrand
import NoodleCore
import NoodleRuntime
import Observation
import WindowsFoundation
import WinUI

/// The welcome, with the Mac's steps: choose an account, or join a Hub; Noodle installs its harness and opens its
/// sign-in; then the starter team it made, whose group Continue opens. Someone with bots, back through Help › Welcome,
/// only sets up the account.
@MainActor final class WelcomePage {
    let root: ScrollViewer
    /// Whether it stays with bots in the sidebar: it was asked for, or shows the team it just made.
    private(set) var stays: Bool
    private let runtime: LocalRuntime
    private let steps: FirstBotSetup
    private let content: StackPanel
    private let hubs: () -> Int
    private let joinHub: () async -> Void
    private let finish: (Foundation.UUID?) -> Void
    private var team: [LinkBot] = []
    private var group: Foundation.UUID?
    private var isClosed = false

    /// `hubs` counts the Hubs joined, and `finish` closes the welcome, on the group to open if it made one.
    init(runtime: LocalRuntime, stays: Bool, hubs: @escaping () -> Int, joinHub: @escaping () async -> Void,
         finish: @escaping (Foundation.UUID?) -> Void) {
        self.runtime = runtime
        self.stays = stays
        self.hubs = hubs
        self.joinHub = joinHub
        self.finish = finish
        steps = FirstBotSetup(setup: runtime.harnessSetup, runtime: runtime.coordinator,
                              accounts: FirstBotSetup.featured.filter(runtime.offeredHarnesses.contains))
        root = Xaml.load("""
        <ScrollViewer xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled"
                      HorizontalContentAlignment="Stretch">
          <Grid Padding="24,72,24,24">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="100*" MaxWidth="760"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <StackPanel Grid.Column="1" Spacing="24">
              <TextBlock Text="Welcome to Noodle" Style="{StaticResource TitleLargeTextBlockStyle}" HorizontalAlignment="Center" TextWrapping="Wrap"/>
              <StackPanel x:Name="Step" Spacing="16"/>
            </StackPanel>
          </Grid>
        </ScrollViewer>
        """) as! ScrollViewer
        content = Xaml.find(root, "Step")
        Task { @MainActor in await runtime.checkHarnesses() }
        draw()
    }

    /// Draws the step, and again whenever the account's state changes, which moves the welcome on by itself.
    private func draw() {
        guard !isClosed else { return }
        withObservationTracking {
            content.children.clear()
            switch steps.step {
            case .harness: accounts()
            case .prepare: prepare()
            case .team: meetTeam()
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.steps.advanceIfReady()
                if self.steps.step == .team, self.team.isEmpty { self.makeTeam() }
                self.draw()
            }
        }
    }

    private func close(on group: Foundation.UUID? = nil) {
        isClosed = true
        finish(group)
    }

    // MARK: Steps

    private func accounts() {
        let joined = hubs() > 0
        var tiles = [tile("Hub", "by invitation", glyph: "&#xE968;", status: joined ? "Joined" : "Not joined", isReady: joined) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                let before = self.hubs()
                await self.joinHub()
                // The Hub's harnesses are enough to make bots, so joining one finishes the welcome.
                if self.hubs() > before, !self.isClosed { self.close() }
            }
        }]
        for provider in steps.accounts {
            let readiness = steps.readiness(provider)
            let made = tile(Self.name(provider), FirstBotSetup.subtitle(provider) ?? "", glyph: "&#xE756;", status: Self.status(readiness),
                            isReady: readiness == .ready) { [weak self] in self?.steps.choose(provider) }
            made.isEnabled = [.install, .signIn, .ready].contains(readiness)
            tiles.append(made)
        }
        let row = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" ColumnSpacing="12"><Grid.ColumnDefinitions>\(
            String(repeating: "<ColumnDefinition/>", count: tiles.count))</Grid.ColumnDefinitions></Grid>
        """) as! Grid
        for (index, tile) in tiles.enumerated() {
            try? Grid.setColumn(tile, Int32(index))
            row.children.append(tile)
        }
        content.children.append(row)
        let later = Self.button("Not Now")
        later.horizontalAlignment = .center
        later.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.close() } }
        content.children.append(later)
    }

    private func tile(_ name: String, _ subtitle: String, glyph: String, status: String, isReady: Bool,
                      _ action: @escaping @MainActor () -> Void) -> Button {
        let tile = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Stretch" Padding="8,20" CornerRadius="8"
                AutomationProperties.Name="\(MessageText.escaped("\(name) \(subtitle), \(status)"))">
          <StackPanel Spacing="6">
            <FontIcon Glyph="\(glyph)" FontSize="28" Margin="0,0,0,4" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            <TextBlock Text="\(MessageText.escaped(name))" Style="{StaticResource BodyStrongTextBlockStyle}" HorizontalAlignment="Center"/>
            <TextBlock Text="\(MessageText.escaped(subtitle))" Style="{StaticResource CaptionTextBlockStyle}" HorizontalAlignment="Center"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            <TextBlock Text="\(status)" Style="{StaticResource CaptionTextBlockStyle}" HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap"
                       Foreground="{ThemeResource \(isReady ? "SystemFillColorSuccessBrush" : "TextFillColorSecondaryBrush")}"/>
          </StackPanel>
        </Button>
        """) as! Button
        tile.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
        return tile
    }

    /// Installing and signing in, as far as they are, then trying again after a stop, and the way back.
    private func prepare() {
        let id = steps.selection, setup = runtime.harnessSetup
        let card = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
              Padding="20" CornerRadius="8" BorderThickness="1" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}"
              BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}">
          <StackPanel x:Name="Rows" Spacing="12">
            <Grid ColumnSpacing="12">
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <FontIcon Glyph="&#xE756;" FontSize="20"/>
              <TextBlock Grid.Column="1" Text="\(Self.name(id))" Style="{StaticResource BodyStrongTextBlockStyle}"/>
              <TextBlock Grid.Column="2" Text="\(Self.status(steps.readiness(id)))" Style="{StaticResource CaptionTextBlockStyle}"
                         VerticalAlignment="Center" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </Grid>
          </StackPanel>
        </Grid>
        """) as! Grid
        let rows: StackPanel = Xaml.find(card, "Rows")
        if let activity = setup.activity[id] {
            // One bar throughout: it fills for a download of known size and runs otherwise, as while waiting for a sign-in.
            let progress = setup.installProgress[id]
            // In a Grid, as ProgressBar has no Swift projection.
            rows.children.append(Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
              <ProgressBar Maximum="1" \(progress.map { "Value=\"\($0)\"" } ?? "IsIndeterminate=\"True\"")/>
            </Grid>
            """) as! Grid)
            rows.children.append(Self.text(runtime.harnessLogins[id]?.browserSignIn != nil ? "Finish signing in with your browser" : activity, "TextFillColorSecondaryBrush"))
        }
        if let challenge = setup.challenges[id] {
            let code = Self.text(challenge.code, "TextFillColorPrimaryBrush", style: "SubtitleTextBlockStyle")
            rows.children.append(code)
            let open = Self.button("Open Sign-In Page", accent: true)
            open.click.addHandler { _, _ in MainActor.assumeIsolated { Browser.open(challenge.url) } }
            rows.children.append(open)
        }
        if let error = setup.errors[id] { rows.children.append(Self.text(error, "SystemFillColorCriticalBrush")) }
        content.children.append(card)

        let actions = StackPanel()
        actions.orientation = .horizontal
        actions.spacing = 8
        actions.horizontalAlignment = .right
        let back = Self.button("Back")
        back.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.steps.back() } }
        actions.children.append(back)
        if setup.activity[id] == nil, setup.challenges[id] == nil {
            let readiness = steps.readiness(id)
            if readiness == .install || readiness == .signIn {
                let again = Self.button(readiness == .install ? "Install" : "Sign In", accent: true)
                again.click.addHandler { [weak self] _, _ in
                    MainActor.assumeIsolated { if readiness == .install { self?.steps.install() } else { self?.steps.signIn() } }
                }
                actions.children.append(again)
            }
        }
        content.children.append(actions)
    }

    private func makeTeam() {
        stays = true
        do {
            guard let made = try runtime.makeStarterTeamIfFirst(on: steps.selection, style: BotEditor.nameStyle) else { return close() }
            (team, group) = (made.team, made.group.id)
        } catch {
            stays = false
            steps.back()
            Task { @MainActor [root] in await Dialog.tell("That didn’t work", error.localizedDescription, over: root) }
        }
    }

    private func meetTeam() {
        guard !team.isEmpty else { return }
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 16
        row.horizontalAlignment = .center
        for (bot, member) in zip(team, StarterTeam.members) {
            // Equal columns, so the middle one sits under the title whatever the roles say.
            let column = Xaml.load("""
            <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="150" Spacing="6">
              <TextBlock Text="\(MessageText.escaped(bot.draft.name))" Style="{StaticResource BodyStrongTextBlockStyle}" HorizontalAlignment="Center"/>
              <TextBlock Text="\(MessageText.escaped(member.role))" Style="{StaticResource CaptionTextBlockStyle}" HorizontalAlignment="Center"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </StackPanel>
            """) as! StackPanel
            column.children.insertAt(0, BotAvatar.element(.bot(id: bot.id, symbol: bot.draft.avatarSymbolName, colour: bot.draft.avatarColorIndex,
                                                              image: bot.draft.avatarImageData), name: bot.draft.name, size: 72))
            row.children.append(column)
        }
        content.children.append(row)
        let go = Self.button("Continue", accent: true)
        go.horizontalAlignment = .center
        go.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let group = self.group else { return }
                try? self.runtime.introduce(in: group)
                self.close(on: group)
            }
        }
        content.children.append(go)
    }

    // MARK: Pieces

    private static func name(_ provider: HarnessProvider) -> String { FirstBotSetup.accountName(provider) ?? provider.displayName }

    /// The download is part of signing in, so a harness that is not installed asks for sign-in too, as on the Mac.
    private static func status(_ readiness: FirstBotSetup.Readiness) -> String {
        switch readiness {
        case .checking: "Checking…"
        case .ready: "Ready"
        case .signIn, .install: "Sign-in required"
        case .unavailable: "Unavailable"
        }
    }

    private static func button(_ title: String, accent: Bool = false) -> Button { HarnessCards.button(title, accent: accent) }

    private static func text(_ words: String, _ brush: String, style: String = "BodyTextBlockStyle") -> TextBlock {
        let block = Xaml.load("""
        <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{StaticResource \(style)}" TextWrapping="Wrap"
                   IsTextSelectionEnabled="True" Foreground="{ThemeResource \(brush)}"/>
        """) as! TextBlock
        block.text = words
        return block
    }

    /// Instead of the conversation after Not Now, until the first bot exists, as the Mac's empty window has it.
    static func firstBotPrompt(_ setUp: @escaping @MainActor () -> Void) -> Grid {
        let prompt = Grid()
        let button = button("Set Up Your First Bot", accent: true)
        button.horizontalAlignment = .center
        button.verticalAlignment = .center
        button.click.addHandler { _, _ in MainActor.assumeIsolated { setUp() } }
        prompt.children.append(button)
        return prompt
    }
}

extension LocalRuntime {
    /// Makes the starter team on the account and their group, for someone with no bots yet; nil for anyone else, archived
    /// bots included. Those made before one fails are taken back, so trying again makes one team.
    func makeStarterTeamIfFirst(on provider: HarnessProvider, style: BotNameStyle) throws -> (team: [LinkBot], group: LinkGroup)? {
        guard bots.isEmpty else { return nil }
        let names = StarterTeam.names(style: style, avoiding: []), faces = StarterTeam.faces(for: names, avoiding: [])
        var team: [LinkBot] = []
        do {
            for (member, (name, face)) in zip(StarterTeam.members, zip(names, faces)) {
                team.append(try hub.create(LinkBotDraft(name: name, provider: provider.rawValue, publicDescription: member.publicDescription,
                                                        backstory: member.backstory, avatarSymbolName: member.symbol,
                                                        avatarColorIndex: member.colorIndex, avatarImageData: face), for: owner))
            }
            let group = try hub.createGroup(LinkGroupDraft(name: StarterTeam.groupName, publicDescription: StarterTeam.groupDescription,
                                                           botIDs: team.map(\.id)), for: owner)
            return (team, group)
        } catch {
            let hub = hub, owner = owner
            Task { @MainActor in for bot in team { try? await hub.delete(bot.id, for: owner) } }
            throw error
        }
    }

    /// Has the group's bots introduce themselves in it.
    func introduce(in group: Foundation.UUID) throws { try hub.introduce(in: group, for: owner) }
}
