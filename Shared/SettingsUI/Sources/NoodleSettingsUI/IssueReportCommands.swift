// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ProductIdentity
import SwiftUI

/// Help menu items that open a new bug report or feature request for the app naming `area`.
public struct IssueReportButtons: View {
    let area: String

    public init(area: String) {
        self.area = area
    }

    public var body: some View {
        Button("Report a Bug") { NSWorkspace.shared.open(IssueReport.url(.bug, area: area)) }
        Button("Request a Feature") { NSWorkspace.shared.open(IssueReport.url(.feature, area: area)) }
    }
}
