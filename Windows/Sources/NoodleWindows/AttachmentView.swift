import Foundation
import HubWire
import NoodleCore
import WinSDK
import WinUI

/// A message's attachments under its words: pictures shown, web links that open in the browser, and other files as a
/// chip with their name and size that opens them. A file that could run is shown in its folder instead, as Noodle
/// Terminal does, since a bot or another device may have sent it.
@MainActor enum AttachmentView {
    /// `file` gives the attachment's local copy, fetching it first if need be.
    static func element(_ attachment: ShownAttachment, file: @escaping () async throws -> URL) -> FrameworkElement {
        if let note = attachment.annotation { return annotation(note) }
        if let url = attachment.url {
            if attachment.detail != nil || attachment.image != nil { return card(url, attachment) }
            return link(url, title: attachment.title)
        }
        let name = MessageText.escaped(attachment.filename)
        if attachment.mediaType.hasPrefix("image/") {
            // Its name until the picture is here, then the picture.
            let holder = Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Left">
              <TextBlock Text="\(name)" Style="{StaticResource CaptionTextBlockStyle}"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </Grid>
            """) as! Grid
            Task { @MainActor in
                guard let url = try? await file() else { return }
                holder.children.clear()
                // In a button, as Image has no Swift projection: a click, Enter or Space opens the picture in the app
                // Windows opens pictures with, as a click on the Mac opens it in Quick Look.
                let picture = Xaml.load("""
                <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="0" BorderThickness="0"
                        Background="Transparent" ToolTipService.ToolTip="Open" AutomationProperties.Name="\(name)">
                  <Image Source="\(MessageText.escaped(url.absoluteString))" MaxHeight="240" MaxWidth="360" Stretch="Uniform"/>
                </Button>
                """) as! Button
                picture.click.addHandler { _, _ in MainActor.assumeIsolated { open(url) } }
                holder.children.append(picture)
            }
            return holder
        }
        let chip = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Left"
                AutomationProperties.Name="\(name)">
          <StackPanel Orientation="Horizontal" Spacing="8">
            <FontIcon Glyph="&#xE8A5;" FontSize="16"/>
            <TextBlock Text="\(name)" TextTrimming="CharacterEllipsis" MaxWidth="320"/>
            <TextBlock Text="\(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file))"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </StackPanel>
        </Button>
        """) as! Button
        // The chip from the event: a weak reference to its Swift wrapper is gone once this returns.
        chip.click.addHandler { sender, _ in
            guard let chip = sender as? Button else { return }
            chip.isEnabled = false
            Task { @MainActor in
                defer { chip.isEnabled = true }
                if let url = try? await file() { open(url) }
            }
        }
        return chip
    }

    /// Web links only; a link to anything else shows where it goes without opening it.
    private static func link(_ url: URL, title: String?) -> FrameworkElement {
        let opens = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        let words = MessageText.escaped(title ?? url.absoluteString)
        let inline = opens ? #"<Hyperlink NavigateUri="\#(MessageText.escaped(url.absoluteString))"><Run Text="\#(words)"/></Hyperlink>"#
                           : #"<Run Text="\#(words)"/>"#
        return Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
          <RichTextBlock IsTextSelectionEnabled="True"><Paragraph>\(inline)</Paragraph></RichTextBlock>
        </Grid>
        """) as! FrameworkElement
    }

    /// A comment on another file of the conversation: which file, the words it is about, and the comment.
    private static func annotation(_ note: ShownAttachment.Annotation) -> FrameworkElement {
        let quote = note.quote.map {
            #"<TextBlock Text="\#(MessageText.escaped("“" + $0 + "”"))" TextWrapping="Wrap" FontStyle="Italic" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>"#
        } ?? ""
        return Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Left" Padding="10,8" CornerRadius="8"
              MaxWidth="420" Background="{ThemeResource SubtleFillColorSecondaryBrush}">
          <StackPanel Spacing="4">
            <TextBlock Text="\(MessageText.escaped("On " + note.source))" Style="{StaticResource CaptionTextBlockStyle}"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            \(quote)
            <TextBlock Text="\(MessageText.escaped(note.comment))" TextWrapping="Wrap" IsTextSelectionEnabled="True"/>
          </StackPanel>
        </Grid>
        """) as! FrameworkElement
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
        let card = Xaml.load("""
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
        """) as! Grid
        if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            card.tapped.addHandler { _, _ in Browser.open(url) }
        }
        return card
    }

    /// Opens a document with its app, or shows a file that could run selected in Explorer.
    private static func open(_ file: URL) {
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
    static func file(for data: Data) -> URL? {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoodleCards", isDirectory: true)
        let file = folder.appendingPathComponent(String(hash, radix: 16))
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
