// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A reaction on one bubble. Text is quoted from the message, so a reader with a different
/// paragraph layout can find it. The occurrence distinguishes identical passages, starting at one.
public struct ReactionPart: Codable, Hashable, Sendable {
    public static let maximumTextLength = 500
    public let text: String?
    public let occurrence: Int
    public let attachmentID: UUID?

    public init(text: String, occurrence: Int = 1) {
        self.text = text
        self.occurrence = occurrence
        attachmentID = nil
    }

    public init(attachmentID: UUID) {
        text = nil
        occurrence = 1
        self.attachmentID = attachmentID
    }

    public func isValid(in body: String, attachmentIDs: [UUID]) -> Bool {
        if let attachmentID { return text == nil && occurrence == 1 && attachmentIDs.contains(attachmentID) }
        return start(in: body) != nil
    }

    /// A quote may span several smaller bubbles here. Mark just the one where its words begin.
    public func segmentIndex(in body: String, layout: MessageTextLayout) -> Int? {
        guard let start = start(in: body) else { return nil }
        return MessageSegment.sourceRanges(in: body, layout: layout).firstIndex { $0.contains(start) }
    }

    private func start(in body: String) -> String.Index? {
        guard attachmentID == nil, let text, occurrence > 0, text.count <= Self.maximumTextLength,
              text.contains(where: { !$0.isWhitespace }) else { return nil }
        var cursor = body.startIndex
        for number in 1...occurrence {
            guard let match = body.range(of: text, range: cursor..<body.endIndex) else { return nil }
            if number == occurrence {
                return body[match].firstIndex { !$0.isWhitespace }
            }
            cursor = body.index(after: match.lowerBound)
        }
        return nil
    }
}

extension MessageSegment {
    /// One target per rendered segment, in the same order as split(_:layout:).
    public static func reactionParts(in body: String, layout: MessageTextLayout) -> [ReactionPart] {
        var previous: [String: (String.Index, Int)] = [:]
        return sourceRanges(in: body, layout: layout).map { range in
            let source = body[range]
            var quote = source.prefix(ReactionPart.maximumTextLength)
            if quote.allSatisfy(\.isWhitespace) {
                quote = source.drop(while: \.isWhitespace).prefix(ReactionPart.maximumTextLength)
            }
            let text = String(quote)
            guard !text.isEmpty else { return ReactionPart(text: text) }
            // Count matches inside other bubbles too. Start after the last known
            // beginning, since a repeated chunk can overlap an earlier match.
            var (cursor, count) = previous[text] ?? (body.startIndex, 0)
            while let match = body.range(of: text, range: cursor..<quote.endIndex), match.lowerBound < quote.startIndex {
                count += 1
                cursor = body.index(after: match.lowerBound)
            }
            previous[text] = (body.index(after: quote.startIndex), count + 1)
            return ReactionPart(text: text, occurrence: count + 1)
        }
    }

    /// Keep the original separators even when chunks display several blank lines as one.
    public static func sourceRanges(in body: String, layout: MessageTextLayout) -> [Range<String.Index>] {
        var cursor = body.startIndex
        var ranges: [Range<String.Index>] = []
        for (segment, source) in pieces(body) {
            let groups: [[String]]
            switch segment {
            case .table: groups = [[source]]
            case .text: groups = layout.groups(source)
            }
            for group in groups {
                var start: String.Index?
                for paragraph in group {
                    guard let range = body.range(of: paragraph, range: cursor..<body.endIndex) else { return [] }
                    if start == nil { start = range.lowerBound }
                    cursor = range.upperBound
                }
                if let start { ranges.append(start..<cursor) }
            }
        }
        return ranges
    }
}
