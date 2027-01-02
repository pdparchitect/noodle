// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore
import NoodlePatch
import WinSDK
import WinUI

/// A message's attachments under its words: pictures shown, web links that open in the browser, and other files as a card
/// with their name and size, and their thumbnail where there is one, that opens them; a patch or a Markdown document
/// opens in Noodle's own viewer. A file that could run is shown in its folder instead, as Noodle
/// Terminal does, since a bot or another device may have sent it.
@MainActor enum AttachmentView {
    /// `file` gives the attachment's local copy, fetching it first if need be, and `thumbnail` its picture without that.
    /// `chat` is the conversation it is in.
    static func element(_ attachment: ShownAttachment, in chat: String, file: @escaping () async throws -> URL,
                        thumbnail: @escaping () async -> URL?, live: (() -> Void)? = nil) -> FrameworkElement {
        if let note = attachment.annotation { return annotation(note) }
        if let url = attachment.url {
            let fallback = CompanionLink(url)?.isNoodlet == true ? "noodlet" : "computer"
            if let live, let button: Button = Xaml.words("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="0" HorizontalAlignment="Left"
                    AutomationProperties.Name="Open \(MessageText.escaped(attachment.title ?? fallback)) live"
                    ToolTipService.ToolTip="Open live view"/>
            """) {
                button.content = card(url, attachment)
                button.click.addHandler { _, _ in MainActor.assumeIsolated { live() } }
                return button
            }
            if attachment.detail != nil || attachment.image != nil { return card(url, attachment) }
            // A shared web page looks like one a message links to.
            if let page = MessageLink.publicWebURL(from: url, preservingFragment: true) { return LinkCard.element(page, title: attachment.title) }
            return link(url, title: attachment.title)
        }
        if let voice = attachment.voice { return voiceMessage(attachment.id, voice, file: file) }
        let name = MessageText.escaped(attachment.filename)
        if attachment.mediaType.hasPrefix("image/"), DesktopSource.isLocal(chat) {
            // Its name until the picture is here, then the picture.
            guard let holder: Grid = Xaml.words("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Left">
              <TextBlock Text="\(name)" Style="{StaticResource CaptionTextBlockStyle}"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </Grid>
            """) else { return MessageText.plain(attachment.filename) }
            Task { @MainActor in
                guard let url = try? await file() else { return }
                // A click, Enter or Space opens the picture in the app
                // Windows opens pictures with, as a click on the Mac opens it in Quick Look.
                guard let picture: Button = Xaml.words("""
                <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="0" BorderThickness="0"
                        Background="Transparent" ToolTipService.ToolTip="Open" AutomationProperties.Name="\(name)">
                  <Image Source="\(MessageText.escaped(url.absoluteString))" MaxHeight="240" MaxWidth="360" Stretch="Uniform"/>
                </Button>
                """) else { return }
                picture.click.addHandler { _, _ in MainActor.assumeIsolated { open(url) } }
                holder.children.clear()
                holder.children.append(picture)
            }
            return holder
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file)
        let isPatch = FileViewer.isPatch(attachment)
        guard let card: Button = Xaml.words("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                HorizontalAlignment="Left" Padding="0" CornerRadius="8" AutomationProperties.Name="\(name)">
          <StackPanel>
            <Grid x:Name="Thumbnail" Width="320" Height="180" Visibility="Collapsed" Background="{ThemeResource SubtleFillColorSecondaryBrush}"/>
            <StackPanel Orientation="Horizontal" Spacing="10" Padding="12,8">
              <FontIcon Glyph="\(isPatch ? "&#xE8AB;" : "&#xE8A5;")" FontSize="16"/>
              <StackPanel>
                <TextBlock x:Name="Name" Text="\(name)" TextTrimming="CharacterEllipsis" MaxWidth="260"/>
                <TextBlock x:Name="Detail" Text="\(size)" Style="{StaticResource CaptionTextBlockStyle}"
                           Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              </StackPanel>
            </StackPanel>
          </StackPanel>
        </Button>
        """) else { return MessageText.plain(attachment.filename) }
        var preview: URL?
        card.click.addHandler { _, _ in
            MainActor.assumeIsolated {
                if DesktopSource.isLocal(chat) {
                    Task { @MainActor in
                        if let url = try? await file() { show(attachment, at: url, in: chat) }
                    }
                } else if let cached = HubSource.cachedAttachment(attachment.id) {
                    show(attachment, at: cached, in: chat)
                } else {
                    AttachmentOpening.present(attachment, in: chat, preview: preview, file: file)
                }
            }
        }
        Task { @MainActor in
            if isPatch {
                // What it changes, once it is here; a Hub's is fetched when it is opened.
                guard DesktopSource.isLocal(chat), let url = try? await file(), let patch = await PatchCache.patch(at: url) else { return }
                (Xaml.find(card, "Name") as TextBlock).text = patch.title(filename: attachment.filename)
                (Xaml.find(card, "Detail") as TextBlock).text = patch.totals
                return
            }
            guard let picture = await thumbnail() else { return }
            preview = picture
            AttachmentOpening.update(attachment.id, preview: picture)
            guard let image: Grid = Xaml.words("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
              <Image Stretch="Uniform" Source="\(MessageText.escaped(picture.absoluteString))"/>
            </Grid>
            """) else { return }
            let holder: Grid = Xaml.find(card, "Thumbnail")
            holder.children.append(image)
            holder.visibility = .visible
        }
        return card
    }

    /// A voice message as the Mac's player shows it: Play, its levels across the recording and how long it is. A click on
    /// the levels shows the transcript, with Copy. A recording Windows cannot play here opens in the app that plays it.
    private static func voiceMessage(_ id: Foundation.UUID, _ voice: ShownAttachment.Voice, file: @escaping () async throws -> URL) -> FrameworkElement {
        // At most 48 bars, each the loudest of the levels it stands for.
        let levels = voice.waveform.isEmpty ? [Float](repeating: 0.1, count: 24) : voice.waveform
        let count = min(48, levels.count)
        let bars = (0..<count).map { index -> String in
            let slice = levels[index * levels.count / count..<max(index * levels.count / count + 1, (index + 1) * levels.count / count)]
            let height = 3 + Int((slice.max() ?? 0) * 21)
            return #"<Rectangle Width="2" Height="\#(height)" RadiusX="1" RadiusY="1" VerticalAlignment="Center" Fill="{ThemeResource TextFillColorSecondaryBrush}"/>"#
        }.joined()
        let seconds = voice.duration.isFinite ? max(0, Int(voice.duration.rounded())) : 0
        let time = "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)"
        let transcript = voice.transcript.map(MessageText.escaped) ?? "No transcript was made for this voice message."
        guard let element: Grid = Xaml.words("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" HorizontalAlignment="Left" Padding="4,2,10,2" CornerRadius="16"
              ColumnSpacing="4" Background="{ThemeResource SubtleFillColorSecondaryBrush}">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Button x:Name="Play" Width="32" Height="32" Padding="0" CornerRadius="16" Style="{StaticResource SubtleButtonStyle}"
                  ToolTipService.ToolTip="Play" AutomationProperties.Name="Play voice message">
            <FontIcon x:Name="PlayIcon" Glyph="&#xE768;" FontSize="14"/>
          </Button>
          <Button x:Name="Transcript" Grid.Column="1" Padding="4,2" Style="{StaticResource SubtleButtonStyle}"
                  ToolTipService.ToolTip="Show Transcript" AutomationProperties.Name="Show Transcript, \(time)">
            <StackPanel Orientation="Horizontal" Spacing="10">
              <StackPanel Orientation="Horizontal" Spacing="1" Height="28">\(bars)</StackPanel>
              <TextBlock Text="\(time)" VerticalAlignment="Center" Style="{StaticResource CaptionTextBlockStyle}"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </StackPanel>
            <Button.Flyout>
              <Flyout>
                <StackPanel Width="320" Spacing="12">
                  <ScrollViewer MaxHeight="260">
                    <TextBlock Text="\(transcript)" TextWrapping="Wrap" IsTextSelectionEnabled="True"\(voice.transcript == nil
                        ? #" Foreground="{ThemeResource TextFillColorSecondaryBrush}""# : "")/>
                  </ScrollViewer>
                  <Button x:Name="CopyTranscript" Content="Copy" HorizontalAlignment="Right" Visibility="\(voice.transcript == nil ? "Collapsed" : "Visible")"/>
                </StackPanel>
              </Flyout>
            </Button.Flyout>
          </Button>
        </Grid>
        """) else { return MessageText.plain(voice.transcript ?? "Voice message") }
        let play: Button = Xaml.find(element, "Play"), icon: FontIcon = Xaml.find(element, "PlayIcon")
        func show(playing: Bool) {
            icon.glyph = playing ? "\u{E769}" : "\u{E768}"
            try? ToolTipService.setToolTip(play, playing ? "Pause" : "Play")
            try? AutomationProperties.setName(play, playing ? "Pause voice message" : "Play voice message")
        }
        play.click.addHandler { _, _ in
            MainActor.assumeIsolated {
                if VoicePlayback.isPlaying(id) { return VoicePlayback.stop() }
                Task { @MainActor in
                    guard let url = try? await file() else { return }
                    if await VoicePlayback.play(id, file: url, stopped: { show(playing: false) }) { show(playing: true) } else { open(url) }
                }
            }
        }
        if let words = voice.transcript {
            (Xaml.find(element, "CopyTranscript") as Button).click.addHandler { _, _ in Clipboard.copy(words) }
        }
        return element
    }

    /// Opens a voice message's transcript, as its menu's Show Transcript does.
    static func showTranscript(in element: FrameworkElement) {
        guard let button = try? element.findName("Transcript") as? Button else { return }
        try? button.flyout?.showAt(button)
    }

    /// Web links only; a link to anything else shows where it goes without opening it.
    private static func link(_ url: URL, title: String?) -> FrameworkElement {
        let opens = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        let words = MessageText.escaped(title ?? url.absoluteString)
        let inline = opens ? #"<Hyperlink NavigateUri="\#(MessageText.escaped(url.absoluteString))"><Run Text="\#(words)"/></Hyperlink>"#
                           : #"<Run Text="\#(words)"/>"#
        return Xaml.words("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
          <RichTextBlock IsTextSelectionEnabled="True"><Paragraph>\(inline)</Paragraph></RichTextBlock>
        </Grid>
        """) ?? MessageText.plain(title ?? url.absoluteString)
    }

    /// A comment on another file of the conversation: which file, the words it is about, marked as the Mac marks them, and
    /// the comment. A quoted message and the comment are drawn as messages are; text quoted from a file is shown as written.
    private static func annotation(_ note: ShownAttachment.Annotation) -> FrameworkElement {
        Xaml.words(annotationMarkup(note)) ?? MessageText.element(note.comment)
    }

    static func annotationMarkup(_ note: ShownAttachment.Annotation) -> String {
        let quote = note.quote.map { quote in
            let words = note.message == nil
                ? "<Paragraph>" + quote.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { #"<Run Text="\#(MessageText.escaped(String($0)))"/>"# }
                    .joined(separator: "<LineBreak/>") + "</Paragraph>"
                : MessageText.paragraphs(quote)
            return """
            <Border BorderThickness="2,0,0,0" BorderBrush="#F7630C" Padding="9,0,0,0">
              <RichTextBlock IsTextSelectionEnabled="True" TextWrapping="Wrap" ContextFlyout="{x:Null}"
                             Foreground="{ThemeResource TextFillColorSecondaryBrush}">\(words)</RichTextBlock>
            </Border>
            """
        } ?? ""
        return """
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" HorizontalAlignment="Left" Padding="12,10" CornerRadius="8"
              MaxWidth="420" Background="{ThemeResource SubtleFillColorSecondaryBrush}">
          <StackPanel Spacing="6">
            <TextBlock Text="\(MessageText.escaped("On " + note.source))" Style="{StaticResource CaptionTextBlockStyle}"
                       TextTrimming="CharacterEllipsis" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            \(quote)
            <RichTextBlock IsTextSelectionEnabled="True" TextWrapping="Wrap" ContextFlyout="{x:Null}">\(MessageText.paragraphs(note.comment))</RichTextBlock>
          </StackPanel>
        </Grid>
        """
    }

    /// A live link's card, as the Hub describes it: its picture, title and what it says under it. A web link opens.
    private static func card(_ url: URL, _ attachment: ShownAttachment) -> FrameworkElement {
        let picture = attachment.image.flatMap { CardPicture.file(for: $0) }.map {
            #"<Image Source="\#(MessageText.escaped($0.absoluteString))" Width="64" Height="64" Stretch="UniformToFill"/>"#
        } ?? ""
        let title = MessageText.escaped(attachment.title ?? url.absoluteString)
        let detail = attachment.detail.map {
            #"<TextBlock Text="\#(MessageText.escaped($0))" TextWrapping="Wrap" MaxWidth="280" Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>"#
        } ?? ""
        guard let card: Grid = Xaml.words("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Left" Padding="10" CornerRadius="8"
              Background="{ThemeResource SubtleFillColorSecondaryBrush}">
          <StackPanel Orientation="Horizontal" Spacing="10">
            \(picture)
            <StackPanel Spacing="2" VerticalAlignment="Center">
              <TextBlock Text="\(title)" Style="{StaticResource BodyStrongTextBlockStyle}" TextWrapping="Wrap" MaxWidth="280"/>
              \(detail)
            </StackPanel>
          </StackPanel>
        </Grid>
        """) else { return MessageText.plain(attachment.title ?? url.absoluteString) }
        if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            card.tapped.addHandler { _, _ in Browser.open(url) }
        }
        return card
    }

    static func show(_ attachment: ShownAttachment, at url: URL, in chat: String) {
        if !FileViewer.show(attachment, file: url, in: chat) { open(url) }
    }

    /// Opens a document with its app, or shows a file that could run selected in Explorer.
    static func open(_ file: URL) {
        let path = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
        if (try? DownloadedAttachment.canOpen(file)) == true {
            _ = ShellExecuteW(nil, "open".wide, path.wide, nil, nil, SW_SHOWNORMAL)
        } else {
            _ = ShellExecuteW(nil, "open".wide, "explorer.exe".wide, "/select,\"\(path)\"".wide, nil, SW_SHOWNORMAL)
        }
    }
}

/// A card's picture, written once to a file named after its contents, since XAML loads pictures from files.
enum CardPicture {
    static func name(for data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }

    static func file(for data: Data) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoodleCards", isDirectory: true)
        let file = folder.appendingPathComponent(name(for: data))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try AtomicFile.write(data, to: file)
            return file
        } catch {
            return nil
        }
    }
}
