// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// How a picker or Add Tools finds what was typed: every word of the query somewhere in what a row shows, such as its
/// name and description, in any order, whatever the case or accents.
public enum SearchQuery {
    public static func matches(_ query: String, _ fields: [String?]) -> Bool {
        let text = fields.compactMap { $0 }.joined(separator: "\n")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
