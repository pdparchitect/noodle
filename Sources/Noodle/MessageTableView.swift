// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import NoodleCore
import HubLink

/// A Markdown table drawn as its own bubble, sortable in place and folded when long.
struct MessageTableView<Menu: View>: View {
    @Environment(NoodleStore.self) private var store
    let message: ChatMessage
    let table: MessageTable
    /// The message's context menu, given the table as currently shown.
    let menu: (MessageTable) -> Menu
    @State private var sort: MessageTableSort?
    @State private var hovering = false
    @State private var showingAll = false
    @State private var gridWidth: CGFloat?

    var body: some View {
        let shown = table.sorted(by: sort)
        // A table that fits hugs its columns; a wider one fills the bubble and scrolls inside it.
        // One measured view rather than ViewThatFits, which keeps both candidates for VoiceOver.
        content
            .frame(maxWidth: gridWidth, alignment: .leading)
            .overlay { menu(shown) }
        .overlay(alignment: .topTrailing) {
            if hovering { MessageTableActions(table: shown) { store.errorMessage = $0 }.padding(4) }
        }
        .onHover { hovering = $0 }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                MessageTableGrid(table: table, message: message, rowLimit: table.folds ? MessageTable.foldedRowCount : nil, sort: $sort)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { gridWidth = $0 }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if table.folds {
                Divider().opacity(0.6)
                Button { showingAll = true } label: {
                    Label("\(table.rows.count - MessageTable.foldedRowCount) more rows", systemImage: "tablecells")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showingAll, arrowEdge: .bottom) {
                    MessageTableReader(message: message, table: table, sort: $sort, close: { showingAll = false })
                        .environment(store)
                }
            }
        }
    }
}

struct MessageTableReader: View {
    @Environment(NoodleStore.self) private var store
    let message: ChatMessage
    let table: MessageTable
    @Binding var sort: MessageTableSort?
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Table").font(.headline)
                Text("\(table.rows.count) rows").foregroundStyle(.secondary)
                Spacer()
                MessageTableActions(table: table.sorted(by: sort)) { store.errorMessage = $0 }
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Close")
                    .accessibilityLabel("Close")
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            ScrollView([.vertical, .horizontal]) {
                MessageTableGrid(table: table, message: message, sort: $sort)
                    .padding(12)
            }
        }
        .foregroundStyle(Color.primary)
        .frame(width: min(600, (NSScreen.main?.visibleFrame.width ?? 800) - 80),
               height: min(540, (NSScreen.main?.visibleFrame.height ?? 700) - 100))
        .modifier(MessageReaderAnnotations(message: message))
    }
}
