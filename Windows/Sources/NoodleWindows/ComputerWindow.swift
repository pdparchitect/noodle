// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import Observation
import WinSDK
import WinUI

/// One live window per Hub item. Computers may also have a terminal or files.
@MainActor final class ComputerWindow {
    struct Key: Hashable {
        let hub: ObjectIdentifier
        let item: LinkItem
    }
    private static var opened: [Key: ComputerWindow] = [:]

    static func action(for computer: LinkComputer, status: LinkStatus?) -> String? {
        guard status?.offersComputers != false else { return nil }
        let parts = HubComputerPart.offered(card: false, kept: computer, status: status)
        guard let first = parts.first else { return nil }
        return parts.count > 1 ? "Open" : first.title
    }

    static func show(on chats: HubChats, computer: Foundation.UUID, title: String, card: LinkRequest? = nil) {
        show(on: chats, item: .computer(computer), title: title, card: card)
    }

    static func show(on chats: HubChats, item: LinkItem, title: String, card: LinkRequest? = nil) {
        guard chats.offers(item) else { return }
        let key = Key(hub: chats.id, item: item)
        if let viewer = opened[key] {
            if let card {
                viewer.card = card
                if let part = viewer.offered.first { viewer.show(part, restart: part == .live) }
            } else if viewer.part == .live && viewer.session?.failure != nil {
                viewer.show(.live, restart: true)
            }
            try? viewer.window.activate()
            return
        }
        let viewer = ComputerWindow(title: title, chats: chats, item: item, card: card)
        opened[key] = viewer
        viewer.window.closed.addHandler { _, _ in
            MainActor.assumeIsolated {
                guard let viewer = opened.removeValue(forKey: key) else { return }
                viewer.files?.close()
                viewer.terminal?.close()
                viewer.stopDesktop()
                viewer.window.content = nil
                viewer.window.systemBackdrop = nil
            }
        }
        if case .computer = item {
            viewer.trackParts()
        } else {
            viewer.mode.visibility = .collapsed
            viewer.show(.live)
        }
        try? viewer.window.activate()
    }

    static func type(_ unit: UInt16, in target: HWND?) -> Bool {
        guard !opened.isEmpty, let target, let window = GetAncestor(target, UINT(GA_ROOT)), window == GetForegroundWindow(),
              let viewer = opened.values.first(where: { MainWindow.handle(of: $0.window) == window }) else { return false }
        if viewer.part == .terminal { return viewer.terminal?.type(unit) == true }
        return viewer.canvas?.type(unit) == true
    }

    static func closeExcept(_ hubs: [HubChats]) {
        let kept = Set(hubs.map(\.id))
        for (key, viewer) in opened where !kept.contains(key.hub) || !viewer.chats.offers(key.item) {
            viewer.stopDesktop()
            try? viewer.window.close()
        }
    }

    private let window = Window()
    private let chats: HubChats
    private let root: Grid
    private let viewport: Grid
    private let notice: TextBlock
    private let message: TextBlock
    private let retry: Button
    private let pasteButton: Button
    private let item: LinkItem
    private var computer: Foundation.UUID? { if case .computer(let id) = item { return id }; return nil }
    private var card: LinkRequest?
    private var part: HubComputerPart?
    private var files: ComputerFilesPane?
    private var terminal: ComputerTerminalPane?
    private let mode: SelectorBar
    private let desktop: Grid
    private let browser: Grid
    private let shell: Grid
    private var request: LinkRequest { card ?? .openOwn(item) }
    private var session: LiveSession?
    private var canvas: DesktopCanvas?

    private init(title: String, chats: HubChats, item: LinkItem, card: LinkRequest?) {
        self.item = item
        self.card = card
        self.chats = chats
        window.title = "\(title) — \(chats.hubName)"
        window.systemBackdrop = MicaBackdrop()
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid x:Name="Header" Padding="12,0" ColumnSpacing="12">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <SelectorBar x:Name="Mode" AutomationProperties.Name="Show">
              <SelectorBarItem x:Name="DesktopItem" Text="Desktop"/>
              <SelectorBarItem x:Name="TerminalItem" Text="Terminal"/>
              <SelectorBarItem x:Name="FilesItem" Text="Files"/>
            </SelectorBar>
            <TextBlock Grid.Column="1" x:Name="Notice" VerticalAlignment="Center" TextAlignment="Right" TextTrimming="CharacterEllipsis"/>
            <Button Grid.Column="2" x:Name="Paste" Content="Paste" ToolTipService.ToolTip="Paste text (Ctrl+V)" Visibility="Collapsed"/>
          </Grid>
          <Grid x:Name="Shell" Grid.Row="1" Visibility="Collapsed"/>
          <Grid x:Name="Browser" Grid.Row="1" Visibility="Collapsed"/>
          <Grid x:Name="Desktop" Grid.Row="1" Background="{ThemeResource LayerFillColorDefaultBrush}">
            <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="480" Padding="20" Spacing="16">
              <TextBlock x:Name="Message" TextAlignment="Center" TextWrapping="Wrap"/>
              <Button x:Name="Retry" HorizontalAlignment="Center" Content="Retry" Visibility="Collapsed"/>
            </StackPanel>
            <Grid x:Name="Viewport"/>
          </Grid>
        </Grid>
        """) as! Grid
        mode = Xaml.find(root, "Mode")
        desktop = Xaml.find(root, "Desktop")
        browser = Xaml.find(root, "Browser")
        shell = Xaml.find(root, "Shell")
        viewport = Xaml.find(root, "Viewport")
        notice = Xaml.find(root, "Notice")
        message = Xaml.find(root, "Message")
        retry = Xaml.find(root, "Retry")
        pasteButton = Xaml.find(root, "Paste")
        pasteButton.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let canvas = self.canvas, (try? canvas.root.focus(.programmatic)) == true else { return }
                self.paste()
            }
        }
        window.content = root
        MainWindow.setIcon(of: window)
        try? window.appWindow?.resize(.init(width: 1100, height: 760))
        mode.selectionChanged.addHandler { [weak self] sender, _ in
            MainActor.assumeIsolated {
                guard self?.part != nil, let item = sender?.selectedItem, item.visibility == .visible else { return }
                switch item.name {
                case "DesktopItem": self?.show(.live)
                case "FilesItem": self?.show(.files)
                case "TerminalItem": self?.show(.terminal)
                default: break
                }
            }
        }
        window.activated.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                self?.session?.gamepad.active = args?.windowActivationState != .deactivated
            }
        }
        retry.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.show(.live, restart: true)
            }
        }
    }

    private var kept: LinkComputer? { chats.computers.first { $0.id == computer } }
    private var offered: [HubComputerPart] { HubComputerPart.offered(card: card != nil, kept: kept, status: chats.pairing.status) }

    private func trackParts() {
        guard chats.offersComputers else { return }
        let (kept, offered) = withObservationTracking { (self.kept, self.offered) } onChange: { [weak self] in
            Task { @MainActor in self?.trackParts() }
        }
        // A card can open live before its computer is known to have no screen.
        let hasNoScreen = kept?.hasDesktop == false
        (Xaml.find(root, "DesktopItem") as SelectorBarItem).visibility =
            offered.contains(.live) || (part == .live && !hasNoScreen) ? .visible : .collapsed
        (Xaml.find(root, "FilesItem") as SelectorBarItem).visibility = offered.contains(.files) || files != nil ? .visible : .collapsed
        (Xaml.find(root, "TerminalItem") as SelectorBarItem).visibility = offered.contains(.terminal) || terminal != nil ? .visible : .collapsed
        if part == nil || (part == .live && hasNoScreen), let first = offered.first { show(first) }
        if card != nil && kept == nil && !askedForComputers {
            askedForComputers = true
            Task { [chats] in try? await chats.loadComputers() }
        }
    }

    private var askedForComputers = false

    private func show(_ next: HubComputerPart, restart: Bool = false) {
        guard part != next || restart else { return }
        part = next
        if next != .terminal { terminal?.hide() }
        stopDesktop()
        desktop.visibility = next == .live ? .visible : .collapsed
        browser.visibility = next == .files ? .visible : .collapsed
        shell.visibility = next == .terminal ? .visible : .collapsed
        notice.text = ""
        let name = switch next {
        case .live: "DesktopItem"
        case .files: "FilesItem"
        case .terminal: "TerminalItem"
        }
        let item: SelectorBarItem = Xaml.find(root, name)
        item.visibility = .visible
        mode.selectedItem = item
        if next == .terminal, let computer {
            if terminal == nil {
                let pane = ComputerTerminalPane { [computer, chats] in HubComputerTerminal(computer: computer, on: chats.pairing) }
                terminal = pane
                shell.children.append(pane.root)
            }
            terminal?.focus()
            return
        }
        if next == .files, let computer {
            if files == nil {
                let pane = ComputerFilesPane(window: window, files: HubComputerFiles(computer: computer, on: chats.pairing))
                files = pane
                browser.children.append(pane.root)
                pane.start()
            }
            return
        }
        let session = LiveSession()
        let canvas = DesktopCanvas(session: session)
        canvas.paste = { [weak self] in self?.paste() }
        viewport.children.append(canvas.root)
        self.session = session
        if let handle = MainWindow.handle(of: window) { session.gamepad.active = GetForegroundWindow() == handle }
        self.canvas = canvas
        canvas.root.opacity = 0
        session.changed = { [weak self] in self?.update() }
        update()
        session.start(on: chats.pairing, request: request)
    }

    private func paste() {
        guard let session, let canvas, let handle = MainWindow.handle(of: window) else { return }
        session.paste(focused: {
            self.session === session && canvas.root.focusState != .unfocused &&
                handle == GetForegroundWindow()
        }, read: Clipboard.text)
    }

    private func update() {
        guard let session else { return }
        pasteButton.visibility = session.picture != nil && session.pasteAvailable ? .visible : .collapsed
        pasteButton.isEnabled = !session.pastePending
        notice.text = session.pasteProblem ?? session.notice?.title ?? ""
        message.text = session.failure ?? (session.picture == nil ? "Connecting…" : "")
        retry.visibility = session.failure == nil ? .collapsed : .visible
        viewport.visibility = session.failure == nil ? .visible : .collapsed
        if session.picture != nil { canvas?.root.opacity = 1 }
        do { try canvas?.refresh() } catch {
            message.text = error.localizedDescription
            retry.visibility = .visible
            viewport.visibility = .collapsed
            stopDesktop()
        }
    }

    private func stopDesktop() {
        pasteButton.visibility = .collapsed
        session?.close()
        session = nil
        viewport.children.clear()
        canvas = nil
    }
}
