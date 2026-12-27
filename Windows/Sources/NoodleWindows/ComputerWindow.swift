import Foundation
import HubClient
import HubLink
import WinSDK
import WinUI

/// Each computer has one window, whether opened from a card or from Computers.
@MainActor final class ComputerWindow {
    struct Key: Hashable {
        let hub: ObjectIdentifier
        let computer: Foundation.UUID
    }
    private static var opened: [Key: ComputerWindow] = [:]

    static func show(on chats: HubChats, computer: Foundation.UUID, title: String, request: LinkRequest) {
        let key = Key(hub: chats.id, computer: computer)
        if let viewer = opened[key] {
            if viewer.session == nil || viewer.session?.failure != nil { viewer.startDesktop(request) }
            try? viewer.window.activate()
            return
        }
        let viewer = ComputerWindow(title: title, chats: chats)
        opened[key] = viewer
        viewer.window.closed.addHandler { _, _ in
            MainActor.assumeIsolated {
                guard let viewer = opened.removeValue(forKey: key) else { return }
                viewer.stopDesktop()
                viewer.window.content = nil
                viewer.window.systemBackdrop = nil
            }
        }
        try? viewer.window.activate()
        viewer.startDesktop(request)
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
    private var request: LinkRequest?
    private var session: LiveSession?
    private var canvas: DesktopCanvas?

    private init(title: String, chats: HubChats) {
        self.chats = chats
        window.title = "\(title) — \(chats.hubName)"
        window.systemBackdrop = MicaBackdrop()
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid x:Name="Header" Padding="16,10" ColumnSpacing="12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <TextBlock Style="{StaticResource BodyStrongTextBlockStyle}" Text="Desktop"/>
            <TextBlock Grid.Column="1" x:Name="Notice" TextAlignment="Right" TextTrimming="CharacterEllipsis"/>
          </Grid>
          <Grid Grid.Row="1" Background="{ThemeResource LayerFillColorDefaultBrush}">
            <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="480" Padding="20" Spacing="16">
              <TextBlock x:Name="Message" TextAlignment="Center" TextWrapping="Wrap"/>
              <Button x:Name="Retry" HorizontalAlignment="Center" Content="Retry" Visibility="Collapsed"/>
            </StackPanel>
            <Grid x:Name="Viewport"/>
          </Grid>
        </Grid>
        """) as! Grid
        viewport = Xaml.find(root, "Viewport")
        notice = Xaml.find(root, "Notice")
        message = Xaml.find(root, "Message")
        retry = Xaml.find(root, "Retry")
        window.content = root
        MainWindow.setIcon(of: window)
        try? window.appWindow?.resize(.init(width: 1100, height: 760))
        retry.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let request = self.request else { return }
                self.startDesktop(request)
            }
        }
    }

    private func startDesktop(_ request: LinkRequest) {
        stopDesktop()
        self.request = request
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
