import Foundation
import HubWire
import WinSDK
import WinUI

/// A message's attachments under its words: pictures shown, web links that open in the browser, and other files as a
/// chip with their name and size that opens them. A file that could run is shown in its folder instead, as Noodle
/// Terminal does, since a bot or another device may have sent it.
@MainActor enum AttachmentView {
    /// `file` gives the attachment's local copy, fetching it first if need be.
    static func element(_ attachment: ShownAttachment, file: @escaping () async throws -> URL) -> FrameworkElement {
        if let url = attachment.url {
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
                // Inside a Grid, as Image has no Swift projection.
                holder.children.append(Xaml.load("""
                <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                  <Image Source="\(MessageText.escaped(url.absoluteString))" MaxHeight="240" MaxWidth="360" Stretch="Uniform"
                         AutomationProperties.Name="\(name)"/>
                </Grid>
                """) as! UIElement)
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
        chip.click.addHandler { [weak chip] _, _ in
            guard let chip else { return }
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
