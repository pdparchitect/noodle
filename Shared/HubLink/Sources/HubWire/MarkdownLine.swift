// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The block markdown bots write, one line at a time, for apps that draw it themselves rather than through Foundation's
/// parser, which only Apple platforms have: Noodle Terminal, and Noodle for Windows. Each line's words are still inline
/// markdown, for `InlineMarkdown.runs`.
public enum MarkdownLine: Equatable, Sendable {
    case blank
    /// A line inside a fenced code block, as written.
    case code(String)
    /// A thematic break, such as `---`.
    case rule
    case heading(String)
    /// `indent` is the spaces before the marker, so nested items can be drawn nested.
    case bullet(indent: String, text: String)
    /// `marker` is the number and its `.` or `)`.
    case numbered(indent: String, marker: String, text: String)
    case quote(String)
    case text(String)

    /// Each line of `body` as what it is. The fences around a code block are left out. Lines end at any newline, so
    /// `\r\n` and a lone `\r` end them as `\n` does.
    public static func lines(of body: String) -> [MarkdownLine] {
        var lines: [MarkdownLine] = []
        var inCode = false
        for raw in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCode.toggle()
            } else if inCode {
                lines.append(.code(line))
            } else if trimmed.isEmpty {
                lines.append(.blank)
            } else if trimmed.count >= 3, Set(trimmed.filter { $0 != " " }).count == 1, "-*_".contains(trimmed.first!) {
                lines.append(.rule)
            } else if let marker = trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                lines.append(.heading(String(trimmed[marker.upperBound...])))
            } else if let marker = line.range(of: #"^\s*[-*+]\s+"#, options: .regularExpression) {
                lines.append(.bullet(indent: indent(of: line), text: String(line[marker.upperBound...])))
            } else if let marker = line.range(of: #"^\s*\d+[.)]\s+"#, options: .regularExpression) {
                lines.append(.numbered(indent: indent(of: line), marker: line[marker].trimmingCharacters(in: .whitespaces),
                                       text: String(line[marker.upperBound...])))
            } else if let marker = trimmed.range(of: #"^>\s?"#, options: .regularExpression) {
                lines.append(.quote(String(trimmed[marker.upperBound...])))
            } else {
                lines.append(.text(line))
            }
        }
        return lines
    }

    private static func indent(of line: String) -> String {
        String(line.prefix { $0 == " " || $0 == "\t" })
    }
}
