// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The project's GitHub issue forms, opened with the reporting app already chosen in their Affected area
/// field. Each area is one of that field's options in .github/ISSUE_TEMPLATE, matched exactly or GitHub
/// leaves the field unset.
public enum IssueReport {
    public enum Kind: String, Sendable {
        case bug = "bug_report.yml"
        case feature = "feature_request.yml"
    }

    public static func url(_ kind: Kind, area: String) -> URL {
        var components = URLComponents(string: "https://github.com/pdparchitect/noodle/issues/new")!
        components.queryItems = [URLQueryItem(name: "template", value: kind.rawValue),
                                 URLQueryItem(name: "area", value: area)]
        return components.url!
    }
}
