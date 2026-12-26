import Foundation
import HubWire
import WinUI

/// A message's markdown as selectable WinUI text: headings and strong text bold, emphasis italic, code in a monospaced
/// face, lists with their markers hanging, quotes and code blocks dimmed, and web links that open. Read with HubWire's
/// MarkdownLine and InlineMarkdown, as Noodle Terminal reads it, since Foundation parses markdown only on Apple platforms.
enum MessageText {
    static func element(_ body: String) -> FrameworkElement {
        if let element = (try? XamlReader.load(markup(body))) as? FrameworkElement { return element }
        // Markup WinUI would not read: the words as written, rather than a crash.
        let text = TextBlock()
        text.text = body
        text.textWrapping = .wrap
        text.isTextSelectionEnabled = true
        text.contextFlyout = nil
        return text
    }

    static func markup(_ body: String) -> String {
        // In a Grid, as RichTextBlock has no Swift projection to cast it to. Without a menu of its own, which offers
        // only Select All, right-clicking the words opens the message's menu, with Copy and the reactions.
        """
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <RichTextBlock IsTextSelectionEnabled="True" TextWrapping="Wrap" ContextFlyout="{x:Null}">\(paragraphs(body))</RichTextBlock>
        </Grid>
        """
    }

    /// The markdown's paragraphs, for a RichTextBlock.
    static func paragraphs(_ body: String) -> String {
        var paragraphs = ""
        for line in MarkdownLine.lines(of: body) {
            switch line {
            case .blank:
                paragraphs += "<Paragraph/>"
            case .code(let code):
                paragraphs += #"<Paragraph Foreground="{ThemeResource TextFillColorSecondaryBrush}">"# + run(code, code: true) + "</Paragraph>"
            case .rule:
                paragraphs += #"<Paragraph Foreground="{ThemeResource TextFillColorTertiaryBrush}">"# + run(String(repeating: "─", count: 20)) + "</Paragraph>"
            case .heading(let text):
                paragraphs += #"<Paragraph FontWeight="SemiBold">"# + inline(text) + "</Paragraph>"
            case .bullet(let indent, let text):
                paragraphs += item(text, marker: "•", depth: indent.count / 2)
            case .numbered(let indent, let number, let text):
                paragraphs += item(text, marker: number, depth: indent.count / 2)
            case .quote(let text):
                paragraphs += #"<Paragraph Foreground="{ThemeResource TextFillColorSecondaryBrush}">"# + run("│ ") + inline(text) + "</Paragraph>"
            case .text(let text):
                paragraphs += "<Paragraph>" + inline(text) + "</Paragraph>"
            }
        }
        return paragraphs
    }

    /// A list item, its later lines lined up under its words rather than its marker.
    private static func item(_ text: String, marker: String, depth: Int) -> String {
        let hang = marker.count > 1 ? 22 : 14
        return #"<Paragraph Margin="\#(depth * 16 + hang),0,0,0" TextIndent="-\#(hang)">"# + run(marker + " ") + inline(text) + "</Paragraph>"
    }

    /// A line's inline markdown. Links open only on the web and in mail, as on the Mac.
    static func inline(_ text: String) -> String {
        var result = "", openLink: String?
        for piece in InlineMarkdown.runs(text) {
            if piece.link != openLink {
                if openLink.map(opens) == true { result += "</Hyperlink>" }
                openLink = piece.link
                if let link = openLink, opens(link) { result += #"<Hyperlink NavigateUri="\#(escaped(link))">"# }
            }
            var markup = run(piece.text, code: piece.code)
            if piece.strikethrough { markup = #"<Span TextDecorations="Strikethrough">\#(markup)</Span>"# }
            if piece.emphasis { markup = "<Italic>\(markup)</Italic>" }
            if piece.strong { markup = "<Bold>\(markup)</Bold>" }
            result += markup
        }
        if openLink.map(opens) == true { result += "</Hyperlink>" }
        return result
    }

    private static func opens(_ link: String) -> Bool {
        guard let scheme = URL(string: link)?.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto"].contains(scheme)
    }

    /// Words in an attribute, where XAML keeps their spaces as written.
    private static func run(_ text: String, code: Bool = false) -> String {
        let font = code ? #" FontFamily="Cascadia Mono, Consolas""# : ""
        return #"<Run\#(font) Text="\#(escaped(text))"/>"#
    }

    /// Text for an attribute: XML's own escapes, and a leading brace marked as text rather than a markup extension.
    static func escaped(_ text: String) -> String {
        // XML has no way to write most control characters, and a message has no use for them.
        let text = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\t" }))
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\t", with: "&#9;")
        return escaped.hasPrefix("{") ? "{}" + escaped : escaped
    }
}
