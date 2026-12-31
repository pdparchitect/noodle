// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import UWP
import WindowsFoundation
import WinSDK
import WinUI

/// A fresh picture and its matching clip. A card may belong to someone else's bot in a group.
@MainActor struct NoodletCardPreview {
    let title: String
    let image: Data
    let revision: String?
    let current: () -> Bool
    let clip: (String) async throws -> URL?
}

/// One pointer, including across detached conversation windows. The card owns its hover through its events.
@MainActor final class NoodletHover {
    private static weak var active: NoodletHover?
    private var task: Task<Void, Never>?

    func leave() {
        task?.cancel()
        task = nil
        if Self.active === self { Self.active = nil }
    }

    @discardableResult
    func enter(delay: Duration = .milliseconds(250), animations: @escaping () -> Bool,
               load: @escaping () async -> NoodletCardPreview?, display: @escaping (NoodletCardPreview) -> Bool,
               play: @escaping (URL, @escaping () -> Bool) async -> Void) -> Task<Void, Never>? {
        Self.active?.leave()
        guard animations() else { return nil }
        Self.active = self
        let run = Task {
            guard (try? await Task.sleep(for: delay)) != nil, animations(), !Task.isCancelled,
                  let card = await load(), !Task.isCancelled, card.current(), display(card),
                  let revision = card.revision, !revision.isEmpty, animations(),
                  let file = try? await card.clip(revision), file.isFileURL,
                  !Task.isCancelled, card.current(), animations() else { return }
            await play(file) { !Task.isCancelled && animations() && card.current() }
        }
        task = run
        return run
    }
}

extension NoodletHover {
    private static func animations() -> Bool {
        var enabled: Int32 = 0
        return SystemParametersInfoW(UINT(SPI_GETCLIENTAREAANIMATION), 0, &enabled, 0) && enabled != 0
    }

    static func button(title name: String, image: Data?, load: @escaping () async -> NoodletCardPreview?,
                       open: @escaping () -> Void) -> Button? {
        guard let card: Button = Xaml.words("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                Padding="0" HorizontalAlignment="Left" CornerRadius="8">
          <StackPanel x:Name="Body" Width="280" Background="Transparent">
            <Grid Height="150" CornerRadius="8,8,0,0" Background="{ThemeResource SubtleFillColorSecondaryBrush}">
              <Grid x:Name="Picture"><FontIcon Glyph="&#xECAA;" FontSize="36"/></Grid>
              <Grid x:Name="Clip" IsHitTestVisible="False"/>
            </Grid>
            <TextBlock x:Name="Title" Margin="12,8" Style="{StaticResource BodyStrongTextBlockStyle}"
                       TextTrimming="CharacterEllipsis" MaxLines="1"/>
          </StackPanel>
        </Button>
        """) else { return nil }
        let hover = NoodletHover()
        let body: StackPanel = Xaml.find(card, "Body")
        let picture: Grid = Xaml.find(card, "Picture")
        let title: TextBlock = Xaml.find(card, "Title")
        let layer: Grid = Xaml.find(card, "Clip")
        title.text = name
        try? AutomationProperties.setLabeledBy(card, title)
        if let image, let still = ScreenPicture.image(image) {
            picture.children.clear()
            picture.children.append(still)
        }
        card.click.addHandler { _, _ in MainActor.assumeIsolated { hover.leave(); open() } }
        body.pointerEntered.addHandler { _, _ in
            MainActor.assumeIsolated {
                _ = hover.enter(animations: animations, load: load, display: { fresh in
                    guard picture.isLoaded, let image = ScreenPicture.image(fresh.image) else { return false }
                    picture.children.clear()
                    picture.children.append(image)
                    title.text = fresh.title
                    return true
                }, play: { file, current in await play(file, over: layer, while: current) })
            }
        }
        body.pointerExited.addHandler { _, _ in MainActor.assumeIsolated { hover.leave() } }
        body.pointerCanceled.addHandler { _, _ in MainActor.assumeIsolated { hover.leave() } }
        card.unloaded.addHandler { _, _ in MainActor.assumeIsolated { hover.leave() } }
        return card
    }

    /// WinUI's player stays transparent until video is advancing. The card keeps every click.
    private static func play(_ file: URL, over layer: Grid, while current: () -> Bool) async {
        // Windows N without the Media Feature Pack has no player. Leave the picture alone.
        guard layer.isLoaded, current(),
              let platform = LoadLibraryExW("mfplat.dll".wide, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32)) else { return }
        defer { FreeLibrary(platform) }
        guard let view: MediaPlayerElement = Xaml.words("""
        <MediaPlayerElement xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            AreTransportControlsEnabled="False" AutoPlay="False" IsHitTestVisible="False"
            IsTabStop="False" Opacity="0" Stretch="UniformToFill"/>
        """) else { return }
        layer.children.append(view)
        defer { layer.children.clear() }
        guard let player = view.mediaPlayer, let source = try? MediaSource.createFromUri(Uri(file.absoluteString)) else { return }
        player.isMuted = true
        player.isLoopingEnabled = true
        player.commandManager?.isEnabled = false
        player.source = source
        defer {
            try? player.pause()
            player.source = nil
            try? source.close()
        }
        do {
            try player.play()
            guard let session = player.playbackSession else { return }
            let deadline = ContinuousClock.now + .seconds(6)
            while session.playbackState != .playing || session.naturalVideoWidth == 0 || session.position.duration <= 0 {
                guard current(), ContinuousClock.now < deadline else { return }
                try await Task.sleep(for: .milliseconds(32))
            }
            for step in 1...8 {
                guard current() else { return }
                view.opacity = Double(step) / 8
                try await Task.sleep(for: .milliseconds(20))
            }
            while current(), layer.isLoaded, session.playbackState == .playing {
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch { /* Leaving the card or losing playback restores its picture. */ }
    }
}
