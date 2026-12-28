// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleRuntimeSettings
import SwiftUI

/// What Pion's and Rook's audit logs share: how each kind of entry is named and marked, which kinds the person hides
/// from every log, and how a long entry folds.
enum AuditLog {
    /// The kinds hidden from every log, one per line; kept for the whole app.
    static let hiddenKey = "AuditLog.hiddenKinds"
    /// A longer detail shows this many lines until it is expanded.
    static let collapsedLines = 3

    static func hidden(_ stored: String) -> Set<String> { Set(stored.split(separator: "\n").map(String.init)) }
    static func stored(_ hidden: Set<String>) -> String { hidden.sorted().joined(separator: "\n") }

    /// The kinds the View menu offers: those in the open log, and any hidden, so each can be shown again; by title.
    static func kinds(in events: [String], hidden: Set<String>) -> [String] {
        Set(events).union(hidden).sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    }

    static func title(_ event: String) -> String {
        switch event {
        case "status": "Status Changed"
        case "finding": "Finding"
        case "evidence": "Evidence"
        case "entity": "Entity"
        case "link": "Link"
        case "control": "Control"
        case "mark": "Marked"
        case "severity": "Severity Set"
        case "staff": "Team Changed"
        case "computer": "Computers Changed"
        case "opened": "Opened"
        default: event.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func symbol(_ event: String) -> String {
        switch event {
        case "status": "arrow.triangle.swap"
        case "finding": "exclamationmark"
        case "evidence": "doc.text.magnifyingglass"
        case "entity": "cube"
        case "link": "arrow.right"
        case "control": "lock.shield"
        case "mark": "flag"
        case "severity": "exclamationmark.triangle"
        case "staff": "person.2.fill"
        case "computer": "desktopcomputer"
        case "opened": "flag.fill"
        default: "circle.fill"
        }
    }
}

/// An entry's detail: its first few lines, with Show More under it when there is more.
struct AuditDetail: View {
    let text: String
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            styled(Text(text))
                .lineLimit(expanded ? nil : AuditLog.collapsedLines)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                // The whole text, measured unseen at the same width, says whether the lines shown are all of it.
                .background(alignment: .top) {
                    styled(Text(text))
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if expanded || fullHeight > shownHeight + 1 {
                Button(expanded ? "Show Less" : "Show More") { expanded.toggle() }
                    .buttonStyle(.accentLink)
                    .font(.caption)
            }
        }
    }

    private func styled(_ text: Text) -> some View {
        text
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// View › Audit Log: a checkmark for each kind of entry, unticked to hide that kind from every log.
struct AuditLogMenu: View {
    /// The kinds in the open log; empty with none open.
    let events: [String]
    @AppStorage(AuditLog.hiddenKey) private var stored = ""

    var body: some View {
        let hidden = AuditLog.hidden(stored)
        let kinds = AuditLog.kinds(in: events, hidden: hidden)
        Menu("Audit Log") {
            Button("Show All") { stored = "" }
                .disabled(hidden.isEmpty)
            Divider()
            ForEach(kinds, id: \.self) { kind in
                Toggle(AuditLog.title(kind), isOn: Binding(get: { !hidden.contains(kind) }, set: { shown in
                    var hidden = AuditLog.hidden(stored)
                    if shown { hidden.remove(kind) } else { hidden.insert(kind) }
                    stored = AuditLog.stored(hidden)
                }))
            }
        }
        .disabled(kinds.isEmpty)
    }
}
