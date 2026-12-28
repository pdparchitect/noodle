// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore
import WinUI

/// A message's markdown as selectable WinUI text: headings and strong text bold, emphasis italic, code in a monospaced
/// face, lists with their markers hanging, quotes and code blocks dimmed, and web links that open. Read with HubWire's
/// MarkdownLine and InlineMarkdown, as Noodle Terminal reads it, since Foundation parses markdown only on Apple platforms.
enum MessageText {
    /// The bots the words can name, coloured, and with `open` given, opening their profile from a click, as on the Mac.
    static func element(_ body: String, mentions: [ShownMention] = [],
                        open: (@MainActor (ShownMention, FrameworkElement) -> Void)? = nil) -> FrameworkElement {
        var found: [ShownMention] = []
        if let element: FrameworkElement = Xaml.words(markup(body, mentions: mentions, found: &found)) {
            if let open {
                for (index, mention) in found.enumerated() {
                    // The words held strongly: a weak reference to their Swift wrapper is gone once this returns.
                    (try? element.findName("Mention\(index)") as? Hyperlink)?.click.addHandler { [element] _, _ in
                        MainActor.assumeIsolated { open(mention, element) }
                    }
                }
            }
            return element
        }
        return plain(body)
    }

    /// Words as written, for markup WinUI would not read.
    static func plain(_ body: String) -> FrameworkElement {
        let text = TextBlock()
        text.text = body
        text.textWrapping = .wrap
        text.isTextSelectionEnabled = true
        text.contextFlyout = nil
        return text
    }

    static func markup(_ body: String) -> String {
        var found: [ShownMention] = []
        return markup(body, mentions: [], found: &found)
    }

    /// `found` gets each mention marked, in the order of their names, Mention0 onwards.
    static func markup(_ body: String, mentions: [ShownMention], found: inout [ShownMention]) -> String {
        // In a Grid, as RichTextBlock has no Swift projection to cast it to. Without a menu of its own, which offers
        // only Select All, right-clicking the words opens the message's menu, with Copy and the reactions.
        """
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <RichTextBlock IsTextSelectionEnabled="True" TextWrapping="Wrap" ContextFlyout="{x:Null}">\(paragraphs(body, mentions: mentions, found: &found))</RichTextBlock>
        </Grid>
        """
    }

    /// The markdown's paragraphs, for a RichTextBlock.
    static func paragraphs(_ body: String) -> String {
        var found: [ShownMention] = []
        return paragraphs(body, mentions: [], found: &found)
    }

    private static func paragraphs(_ body: String, mentions: [ShownMention], found: inout [ShownMention]) -> String {
        func inline(_ text: String) -> String { Self.inline(text, mentions: mentions, found: &found) }
        func item(_ text: String, marker: String, depth: Int) -> String {
            Self.item(inline(text), marker: marker, depth: depth)
        }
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
    private static func item(_ words: String, marker: String, depth: Int) -> String {
        let hang = marker.count > 1 ? 22 : 14
        return #"<Paragraph Margin="\#(depth * 16 + hang),0,0,0" TextIndent="-\#(hang)">"# + run(marker + " ") + words + "</Paragraph>"
    }

    /// A line's inline markdown. Links open only on the web and in mail, as on the Mac.
    static func inline(_ text: String) -> String {
        var found: [ShownMention] = []
        return inline(text, mentions: [], found: &found)
    }

    private static func inline(_ text: String, mentions: [ShownMention], found: inout [ShownMention]) -> String {
        let agents = mentions.map { AgentRecord(id: $0.bot, displayName: $0.name) }
        var result = "", openLink: String?
        for piece in InlineMarkdown.runs(text) {
            if piece.link != openLink {
                if openLink.map(opens) == true { result += "</Hyperlink>" }
                openLink = piece.link
                if let link = openLink, opens(link) { result += #"<Hyperlink NavigateUri="\#(escaped(link))">"# }
            }
            var markup = piece.code || piece.link != nil || agents.isEmpty ? run(piece.text, code: piece.code)
                : marked(piece.text, among: agents, mentions: mentions, found: &found)
            if piece.strikethrough { markup = #"<Span TextDecorations="Strikethrough">\#(markup)</Span>"# }
            if piece.emphasis { markup = "<Italic>\(markup)</Italic>" }
            if piece.strong { markup = "<Bold>\(markup)</Bold>" }
            result += markup
        }
        if openLink.map(opens) == true { result += "</Hyperlink>" }
        return result
    }

    /// Words with each bot they name, as GroupLead finds them, in the accent colour as a link without its underline.
    private static func marked(_ text: String, among agents: [AgentRecord], mentions: [ShownMention], found: inout [ShownMention]) -> String {
        var result = "", rest = text.startIndex
        for name in GroupLead.names(in: text, among: agents) {
            guard let mention = mentions.first(where: { $0.bot == name.agent }) else { continue }
            if rest < name.range.lowerBound { result += run(String(text[rest..<name.range.lowerBound])) }
            result += #"<Hyperlink x:Name="Mention\#(found.count)" UnderlineStyle="None" Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}">"#
                + run(String(text[name.range])) + "</Hyperlink>"
            found.append(mention)
            rest = name.range.upperBound
        }
        if rest < text.endIndex || result.isEmpty { result += run(String(text[rest...])) }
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

    /// Text for an attribute: XML's own escapes, and a leading brace marked as text rather than a markup extension, so a
    /// bot named `{Binding}` is shown by its name.
    static func escaped(_ text: String) -> String {
        // XML has no way to write most control characters, U+FFFE or U+FFFF, and the parser refuses markup that holds one.
        let text = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            ($0.value >= 0x20 && $0.value != 0xFFFE && $0.value != 0xFFFF) || $0 == "\t"
        }))
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\t", with: "&#9;")
        return escaped.hasPrefix("{") ? "{}" + escaped : escaped
    }
}
