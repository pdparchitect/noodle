import Foundation
import HubWire
import NoodleCore
import WinSDK
import WinUI

/// A message's attachments under its words: pictures shown, web links that open in the browser, and other files as a
/// chip with their name and size that opens them. A file that could run is shown in its folder instead, as Noodle
/// Terminal does, since a bot or another device may have sent it.
enum AttachmentView {
    static func element(_ attachment: ConversationAttachment, file: URL) -> FrameworkElement {
        if let url = attachment.url {
            return link(url, title: attachment.card?.title)
        }
        if attachment.mediaType.hasPrefix("image/") {
            return Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Left">
              <Image Source="\(MessageText.escaped(file.absoluteString))" MaxHeight="240" MaxWidth="360" Stretch="Uniform"
                     AutomationProperties.Name="\(MessageText.escaped(attachment.originalFilename))"/>
            </Grid>
            """) as! FrameworkElement
        }
        let chip = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Left"
                AutomationProperties.Name="\(MessageText.escaped(attachment.originalFilename))">
          <StackPanel Orientation="Horizontal" Spacing="8">
            <FontIcon Glyph="&#xE8A5;" FontSize="16"/>
            <TextBlock Text="\(MessageText.escaped(attachment.originalFilename))" TextTrimming="CharacterEllipsis" MaxWidth="320"/>
            <TextBlock Text="\(ByteCountFormatter.string(fromByteCount: attachment.byteCount, countStyle: .file))"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </StackPanel>
        </Button>
        """) as! Button
        chip.click.addHandler { _, _ in open(file) }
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
