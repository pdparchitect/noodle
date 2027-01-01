// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WinUI

/// An uncached Hub file gets a window before the first read. Its normal
/// Windows viewer takes over only if the person is still waiting for it.
@MainActor final class AttachmentOpening {
    private static var active: [Foundation.UUID: AttachmentOpening] = [:]
    private let window = Window()
    private let root: Grid
    private let attachment: ShownAttachment
    private let chat: String
    private let file: () async throws -> URL
    private var attempt: Task<Void, Never>?

    static func present(_ attachment: ShownAttachment, in chat: String, preview: URL?,
                        file: @escaping () async throws -> URL) {
        if let existing = active[attachment.id] {
            try? existing.window.activate()
            return
        }
        let opening = AttachmentOpening(attachment, in: chat, file: file)
        active[attachment.id] = opening
        if let preview { update(attachment.id, preview: preview) }
        try? opening.window.activate()
        opening.start()
    }

    static func update(_ id: Foundation.UUID, preview: URL) {
        guard let opening = active[id], let image: Grid = Xaml.words("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
          <Image Stretch="Uniform" Source="\(MessageText.escaped(preview.absoluteString))"/>
        </Grid>
        """) else { return }
        let picture: Grid = Xaml.find(opening.root, "Picture")
        picture.children.clear()
        picture.children.append(image)
    }

    static func closeAll() {
        for opening in Array(active.values) { opening.close() }
    }

    private init(_ attachment: ShownAttachment, in chat: String, file: @escaping () async throws -> URL) {
        self.attachment = attachment
        self.chat = chat
        self.file = file
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="24" RowSpacing="16"
              Background="{ThemeResource LayerFillColorDefaultBrush}">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <TextBlock x:Name="Name" Style="{StaticResource SubtitleTextBlockStyle}" TextTrimming="CharacterEllipsis"/>
          <Grid x:Name="Picture" Grid.Row="1">
            <FontIcon Glyph="&#xE8A5;" FontSize="52" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </Grid>
          <Grid Grid.Row="2" ColumnSpacing="12">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid x:Name="Spinner"><ProgressRing Width="22" Height="22" IsActive="True"/></Grid>
            <TextBlock x:Name="Status" Grid.Column="1" VerticalAlignment="Center" TextWrapping="Wrap" Text="Opening…"/>
            <Button x:Name="Retry" Grid.Column="2" Content="Try Again" Visibility="Collapsed"/>
            <Button x:Name="Done" Grid.Column="3" Content="Done"/>
          </Grid>
        </Grid>
        """) as! Grid
        (Xaml.find(root, "Name") as TextBlock).text = attachment.filename
        window.title = attachment.filename
        window.systemBackdrop = MicaBackdrop()
        window.content = root
        MainWindow.setIcon(of: window)
        try? window.appWindow?.resize(.init(width: 660, height: 500))
        Xaml.onClick(root, "Retry") { [weak self] _, _ in MainActor.assumeIsolated { self?.start() } }
        Xaml.onClick(root, "Done") { [weak self] _, _ in MainActor.assumeIsolated { self?.close() } }
        window.closed.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.stop() } }
    }

    private func stop() {
        attempt?.cancel()
        attempt = nil
        if Self.active[attachment.id] === self { Self.active[attachment.id] = nil }
    }

    private func close() {
        stop()
        try? window.close()
    }

    private func start() {
        guard attempt == nil else { return }
        let retry: Button = Xaml.find(root, "Retry")
        let spinner: Grid = Xaml.find(root, "Spinner")
        let status: TextBlock = Xaml.find(root, "Status")
        retry.visibility = .collapsed
        spinner.visibility = .visible
        status.text = "Opening…"
        attempt = Task { @MainActor [weak self, file] in
            do {
                try Task.checkCancellation()
                let url = try await file()
                guard !Task.isCancelled, let self else { return }
                self.attempt = nil
                self.close()
                AttachmentView.show(self.attachment, at: url, in: self.chat)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.attempt = nil
                spinner.visibility = .collapsed
                status.text = "Couldn’t download this file."
                retry.visibility = .visible
            }
        }
    }
}
