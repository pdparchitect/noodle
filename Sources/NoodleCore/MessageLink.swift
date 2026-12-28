// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

public enum MessageLink {
    #if canImport(Darwin)
    public static func firstPublicWebURL(in markdown: String) -> URL? {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )

        if let attributed = try? AttributedString(markdown: markdown, options: options) {
            for run in attributed.runs {
                if let link = run.link, let safeURL = publicWebURL(from: link) {
                    return safeURL
                }
            }
        }

        guard let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue
        ) else { return nil }

        // Never in code: a name there that ends like a web address, such as session.id or report.md, is not a link.
        let prose = withoutCode(markdown)
        let range = NSRange(prose.startIndex..., in: prose)
        var result: URL?
        detector.enumerateMatches(in: prose, range: range) { match, _, stop in
            guard let candidate = match?.url,
                  let safeURL = publicWebURL(from: candidate) else { return }
            result = safeURL
            stop.pointee = true
        }
        return result
    }

    /// The text with its fenced code blocks and inline code spans taken out, each left as a line break or a space so
    /// the words around them stay apart.
    static func withoutCode(_ markdown: String) -> String {
        var lines: [Substring] = [], inFence = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); lines.append(""); continue }
            lines.append(inFence ? "" : line)
        }
        var result = "", inSpan = false
        for character in lines.joined(separator: "\n") {
            if character == "`" { inSpan.toggle(); result.append(" "); continue }
            // An unclosed backtick never runs past its line.
            if character == "\n" { inSpan = false }
            if !inSpan { result.append(character) }
        }
        return result
    }
    #endif

    /// An http(s) page on the open web in canonical form. `allowingNetworkNames` is as in `PublicHost.isPublic`.
    public static func publicWebURL(from url: URL, preservingFragment: Bool = false, allowingNetworkNames: Bool = false) -> URL? {
        guard let canonical = webURL(from: url, preservingFragment: preservingFragment), let host = canonical.host,
              PublicHost.isPublic(host, allowingNetworkNames: allowingNetworkNames) else { return nil }
        return canonical
    }

    /// An http(s) page in canonical form, which may be on this Mac or the local network.
    public static func webURL(from url: URL, preservingFragment: Bool = false) -> URL? {
        guard url.absoluteString.count <= 2_048,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil,
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty else { return nil }

        var canonical = components
        canonical.scheme = scheme
        canonical.host = rawHost
        if !preservingFragment { canonical.fragment = nil }
        return canonical.url
    }
}
