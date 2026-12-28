// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What a web page says of itself for a link's card: its title and picture, from its Open Graph or Twitter tags, else its
/// own title. For hosts without Apple's LinkPresentation.
public struct PageCard: Equatable, Sendable {
    public var title: String?
    /// A picture anyone on the web may fetch.
    public var picture: URL?

    /// `address` is where the page came from, which a relative picture is under.
    public init(html: String, at address: URL) {
        var values: [String: String] = [:]
        for tag in Self.matches(Self.metaTag, in: html) {
            let attributes = Self.attributes(of: tag[0])
            guard let name = (attributes["property"] ?? attributes["name"])?.lowercased(),
                  let content = attributes["content"].map(Self.text), !content.isEmpty, values[name] == nil else { continue }
            values[name] = content
        }
        title = values["og:title"] ?? values["twitter:title"]
            ?? Self.matches(Self.titleTag, in: html).first.map { Self.text($0[1]) }.flatMap { $0.isEmpty ? nil : $0 }
        title = title.map { String($0.prefix(300)) }
        picture = (values["og:image:secure_url"] ?? values["og:image"] ?? values["og:image:url"] ?? values["twitter:image"] ?? values["twitter:image:src"])
            .flatMap { URL(string: $0, relativeTo: address)?.absoluteURL }.flatMap { MessageLink.publicWebURL(from: $0) }
    }

    // A page can be made to be slow to read. A tag ends at the next one, and a name starts only where no name goes on, so
    // nothing is read again from each place in it.
    private static let metaTag = pattern(#"<meta\b(?:[^<>"']|"[^"]*"|'[^']*')*>"#)
    private static let titleTag = pattern(#"<title\b[^<>]*>([^<]*)</title>"#)
    private static let attribute = pattern(#"(?<![a-zA-Z:_-])([a-zA-Z:_-]++)\s*+=\s*+(?:"([^"]*)"|'([^']*)'|([^\s"'>]++))"#)

    private static func pattern(_ text: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: text, options: .caseInsensitive)
    }

    private static func attributes(of tag: String) -> [String: String] {
        Dictionary(matches(attribute, in: tag).map {
            ($0[1].lowercased(), $0[2...].first { !$0.isEmpty } ?? "")
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Each match with its groups, "" for one that took no part.
    private static func matches(_ expression: NSRegularExpression, in text: String) -> [[String]] {
        let whole = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { match in
            (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : whole.substring(with: match.range(at: $0)) }
        }
    }

    /// The words, with their character references read and on one line.
    private static func text(_ html: String) -> String {
        var result = "", rest = html[...]
        while let start = rest.firstIndex(of: "&") {
            result += rest[..<start]
            rest = rest[start...]
            guard let end = rest.prefix(12).firstIndex(of: ";"), let character = character(rest[rest.index(after: start)..<end]) else {
                result.append("&")
                rest = rest.dropFirst()
                continue
            }
            result.append(character)
            rest = rest[rest.index(after: end)...]
        }
        return (result + rest).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func character(_ name: Substring) -> Character? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst(), isHex = digits.first == "x" || digits.first == "X"
            return UInt32(isHex ? digits.dropFirst() : digits, radix: isHex ? 16 : 10).flatMap(Unicode.Scalar.init).map(Character.init)
        }
        return ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…",
                "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "middot": "·", "copy": "©", "reg": "®"][String(name)]
    }
}
