import Foundation
import HubClient
import HubLink
import Observation
import WinSDK
import WinUI

/// Each computer has one window, whether opened from a card or from Computers.
@MainActor final class ComputerWindow {
    struct Key: Hashable {
        let hub: ObjectIdentifier
        let computer: Foundation.UUID
    }
    private static var opened: [Key: ComputerWindow] = [:]

    private static func available(card: Bool, computer: LinkComputer?, status: LinkStatus?) -> [HubComputerPart] {
        HubComputerPart.offered(card: card, kept: computer, status: status).filter { $0 != .terminal }
    }

    static func action(for computer: LinkComputer, status: LinkStatus?) -> String? {
        let parts = available(card: false, computer: computer, status: status)
        guard let first = parts.first else { return nil }
        return parts.count > 1 ? "Open" : first == .live ? "Desktop" : "Files"
    }

    static func show(on chats: HubChats, computer: Foundation.UUID, title: String, card: LinkRequest? = nil) {
        let key = Key(hub: chats.id, computer: computer)
        if let viewer = opened[key] {
            if let card {
                viewer.card = card
                viewer.show(.live, restart: true)
            } else if viewer.part == .live && viewer.session?.failure != nil {
                viewer.show(.live, restart: true)
            }
            try? viewer.window.activate()
            return
        }
        let viewer = ComputerWindow(title: title, chats: chats, computer: computer, card: card)
        opened[key] = viewer
        viewer.window.closed.addHandler { _, _ in
            MainActor.assumeIsolated {
                guard let viewer = opened.removeValue(forKey: key) else { return }
                viewer.files?.close()
                viewer.stopDesktop()
                viewer.window.content = nil
                viewer.window.systemBackdrop = nil
            }
        }
        viewer.trackParts()
        try? viewer.window.activate()
    }

    static func type(_ unit: UInt16, in target: HWND?) -> Bool {
        guard !opened.isEmpty, let target, let window = GetAncestor(target, UINT(GA_ROOT)), window == GetForegroundWindow(),
              let viewer = opened.values.first(where: { MainWindow.handle(of: $0.window) == window }) else { return false }
        return viewer.canvas?.type(unit) == true
    }

    static func closeExcept(_ hubs: [HubChats]) {
        let kept = Set(hubs.map(\.id))
        for (key, viewer) in opened where !kept.contains(key.hub) {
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
    private let computer: Foundation.UUID
    private var card: LinkRequest?
    private var part: HubComputerPart?
    private var files: ComputerFilesPane?
    private let mode: SelectorBar
    private let desktop: Grid
    private let browser: Grid
    private var request: LinkRequest { card ?? .openComputerSurface(id: computer) }
    private var session: LiveSession?
    private var canvas: DesktopCanvas?

    private init(title: String, chats: HubChats, computer: Foundation.UUID, card: LinkRequest?) {
        self.computer = computer
        self.card = card
        self.chats = chats
        window.title = "\(title) — \(chats.hubName)"
        window.systemBackdrop = MicaBackdrop()
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid x:Name="Header" Padding="12,0" ColumnSpacing="12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <SelectorBar x:Name="Mode" AutomationProperties.Name="Show">
              <SelectorBarItem x:Name="DesktopItem" Text="Desktop"/>
              <SelectorBarItem x:Name="FilesItem" Text="Files"/>
            </SelectorBar>
            <TextBlock Grid.Column="1" x:Name="Notice" VerticalAlignment="Center" TextAlignment="Right" TextTrimming="CharacterEllipsis"/>
          </Grid>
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
        viewport = Xaml.find(root, "Viewport")
        notice = Xaml.find(root, "Notice")
        message = Xaml.find(root, "Message")
        retry = Xaml.find(root, "Retry")
        window.content = root
        MainWindow.setIcon(of: window)
        try? window.appWindow?.resize(.init(width: 1100, height: 760))
        mode.selectionChanged.addHandler { [weak self] sender, _ in
            MainActor.assumeIsolated {
                guard self?.part != nil, let item = sender?.selectedItem, item.visibility == .visible else { return }
                self?.show(item.name == "FilesItem" ? .files : .live)
            }
        }
        retry.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.show(.live, restart: true)
            }
        }
    }

    private func trackParts() {
        let (kept, status) = withObservationTracking {
            (chats.computers.first { $0.id == computer }, chats.pairing.status)
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackParts() }
        }
        let offered = Self.available(card: card != nil, computer: kept, status: status)
        let live: SelectorBarItem = Xaml.find(root, "DesktopItem")
        live.text = kept?.hasDesktop == false ? "Live" : "Desktop"
        live.visibility = offered.contains(.live) || part == .live ? .visible : .collapsed
        (Xaml.find(root, "FilesItem") as SelectorBarItem).visibility = offered.contains(.files) || files != nil ? .visible : .collapsed
        if part == nil, let first = offered.first { show(first) }
        if card != nil && kept == nil && !askedForComputers {
            askedForComputers = true
            Task { [chats] in try? await chats.loadComputers() }
        }
    }

    private var askedForComputers = false

    private func show(_ next: HubComputerPart, restart: Bool = false) {
        guard part != next || restart else { return }
        part = next
        stopDesktop()
        let live = next == .live
        desktop.visibility = live ? .visible : .collapsed
        browser.visibility = live ? .collapsed : .visible
        notice.text = ""
        let item: SelectorBarItem = Xaml.find(root, live ? "DesktopItem" : "FilesItem")
        item.visibility = .visible
        mode.selectedItem = item
        if !live {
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
        viewport.children.append(canvas.root)
        self.session = session
        self.canvas = canvas
        canvas.root.opacity = 0
        session.changed = { [weak self] in self?.update() }
        update()
        session.start(on: chats.pairing, request: request)
    }

    private func update() {
        guard let session else { return }
        notice.text = session.notice?.title ?? ""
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
        session?.close()
        session = nil
        viewport.children.clear()
        canvas = nil
    }
}
