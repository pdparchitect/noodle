// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import PionCore
import SwiftUI

/// The enclosing Investigation editor saves selections, just as it saves working folders.
struct LibrarySettingsRow: View {
    @Binding var items: [PionLibrary.Item]
    @State private var choosing = false

    var body: some View {
        Button { choosing = true } label: {
            HStack(alignment: .firstTextBaseline) {
                Label("Library", systemImage: "books.vertical")
                Spacer()
                Text(items.isEmpty ? "None" : items.map(\.title).joined(separator: ", "))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose Library Items…")
        .help(items.map { "\($0.title): \($0.summary)" }.joined(separator: "\n"))
        .sheet(isPresented: $choosing) { LibraryPickerSheet(items: $items).noodleSheetSizing() }
    }
}

struct LibraryPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding private var items: [PionLibrary.Item]
    @State private var draft: [PionLibrary.Item]
    @State private var library: PionLibrary?
    @State private var search = ""
    // Nil selects the Selected menu item; an empty category shows the whole catalogue.
    @State private var category: String? = ""
    @State private var error: String?

    init(items: Binding<[PionLibrary.Item]>) {
        _items = items
        _draft = State(initialValue: items.wrappedValue)
    }

    private var visibleItems: [PionLibrary.Item] {
        let offered = library?.items ?? []
        // Unavailable selections stay visible so they can be removed.
        let retained = draft.filter { item in !offered.contains { $0.id == item.id } }
        let selectedIDs = Set(draft.map(\.id))
        return (retained + offered).filter {
            $0.matches(search: search, category: category ?? "", selectedIDs: selectedIDs, selectedOnly: category == nil)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(heading: "Library", title: "Apply", enabled: draft != items) { items = draft; dismiss() }
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                TextField("Search Library", text: $search).textFieldStyle(.roundedBorder)
                Picker("Category", selection: $category) {
                    Text("Selected").tag(Optional<String>.none)
                    Divider()
                    Text("All Categories").tag(Optional(""))
                    Divider()
                    ForEach(library?.categories ?? [], id: \.self) { Text($0).tag(Optional($0)) }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let results = visibleItems
                        ForEach(results) { item in
                            Toggle(isOn: Binding(get: { draft.contains { $0.id == item.id } }, set: { selected in
                                draft.removeAll { $0.id == item.id }
                                if selected { draft.append(item) }
                            })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.headline)
                                    Text(item.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    Text(item.category).font(.caption).foregroundStyle(.primary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .toggleStyle(.switch)
                            .padding(12)
                            if item.id != results.last?.id { Divider() }
                        }
                        if results.isEmpty { Text("No matching items.").foregroundStyle(.secondary).padding(20) }
                    }
                }
                .frame(height: 320)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
                if let error { Text(error).foregroundStyle(.red) }
            }.padding(20)
        }
        .frame(width: 540)
        .onAppear {
            do { library = try PionLibrary.bundled() }
            catch { self.error = error.localizedDescription }
        }
    }
}
