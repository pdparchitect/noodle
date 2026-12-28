// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import HubLink
import NoodleCore
import SwiftUI

/// A table in Pion's and Rook's reading style: Noodle's grid, sorted and annotated as in Noodle, in their own frame,
/// with Noodle's Copy and Save as CSV.
struct MarkdownTable: View {
    let table: MessageTable
    /// The message the table is in, so a selection in it can be annotated.
    let message: ChatMessage?
    let failed: (String) -> Void
    @State private var sort: MessageTableSort?
    @State private var hovering = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            MessageTableGrid(table: table, message: message, sort: $sort)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.secondary.opacity(0.2)))
        .overlay(alignment: .topTrailing) {
            if hovering { MessageTableActions(table: table.sorted(by: sort), failed: failed).padding(4) }
        }
        .onHover { hovering = $0 }
    }
}
