// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import NoodleCore
import NoodleSettingsUI

/// One row of the command palette and what choosing it does. Each app lists its own, and Pion and Rook compile this
/// file, so the palette looks and works the same in all of them; what it finds and in what order is NoodleCore's.
struct CommandPaletteItem: Identifiable {
    /// A destructive command asks first, as its menu item does.
    struct Confirmation {
        let title: String
        let message: String
        let button: String
    }

    let id: String
    let kind: CommandPaletteKind
    let title: String
    var detail = ""
    /// What else finds it: a bot's description, a group's bots, the name of what a command acts on.
    var keywords: [String] = []
    /// The command's own shortcut, shown beside it.
    var shortcut: ShortcutDefinition?
    var confirmation: Confirmation?
    let icon: AnyView
    var run: () -> Void
    /// Sends a message typed after its name, for a bot or group that takes one now.
    var send: ((String) -> Void)?

    init(id: String, kind: CommandPaletteKind, title: String, detail: String = "", keywords: [String] = [],
         icon: AnyView, send: ((String) -> Void)? = nil, run: @escaping () -> Void) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.keywords = keywords
        self.icon = icon
        self.send = send
        self.run = run
    }

    /// A command, acting on `target` when it names one, which it is then found by too.
    static func command(_ title: String, symbol: String, on target: String? = nil, shortcut: ShortcutDefinition? = nil,
                        confirmation: Confirmation? = nil, run: @escaping () -> Void) -> Self {
        var item = Self(id: "command:\(title)", kind: .command, title: title, detail: target ?? "",
                        keywords: target.map { [$0] } ?? [],
                        icon: AnyView(Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary)), run: run)
        item.shortcut = shortcut
        item.confirmation = confirmation
        return item
    }
}

extension View {
    /// The command palette over this window, listing `items` when it opens. A command runs once the palette has gone,
    /// so one that opens a sheet can. `namesLeftOut` are bots and groups it doesn't list, so a message to one of them
    /// goes to no other.
    func commandPalette(isPresented: Binding<Bool>, namesLeftOut: @escaping () -> [CommandPaletteEntry<String>] = { [] },
                        items: @escaping () -> [CommandPaletteItem]) -> some View {
        modifier(CommandPalettePresenter(isPresented: isPresented, namesLeftOut: namesLeftOut, items: items))
    }
}

private struct CommandPalettePresenter: ViewModifier {
    @Binding var isPresented: Bool
    let namesLeftOut: () -> [CommandPaletteEntry<String>]
    let items: () -> [CommandPaletteItem]
    @State private var chosen: CommandPaletteItem?
    @State private var confirming: CommandPaletteItem?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: {
                guard let item = chosen else { return }
                chosen = nil
                if item.confirmation != nil { confirming = item } else { item.run() }
            }) {
                CommandPaletteSheet(items: items(), namesLeftOut: namesLeftOut()) { item in
                    chosen = item
                    isPresented = false
                }
            }
            .confirmationDialog(confirming?.confirmation?.title ?? "",
                                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { item in
                Button(item.confirmation?.button ?? item.title, role: .destructive, action: item.run)
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.confirmation?.message ?? "")
            }
    }
}

/// A search field over a list of what it finds. The arrow keys move through the list, Return chooses and Escape closes.
struct CommandPaletteSheet: View {
    let items: [CommandPaletteItem]
    var namesLeftOut: [CommandPaletteEntry<String>] = []
    let choose: (CommandPaletteItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var selection: String?
    @FocusState private var focused: Bool

    private var results: [CommandPaletteItem] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = items.map { CommandPaletteEntry(id: $0.id, kind: $0.kind, title: $0.title, keywords: $0.keywords,
                                                        takesMessages: $0.send != nil) }
        guard let message = CommandPalette.message(in: text, to: entries + namesLeftOut) else {
            return CommandPalette.results(entries, for: text).compactMap { byID[$0.id] }
        }
        // Choosing one opens it, as without a message, and sends it.
        return message.recipients.compactMap { byID[$0.id] }.map { item in
            var row = item
            row.detail = "Send “\(message.body)”"
            row.run = { item.run(); item.send?(message.body) }
            return row
        }
    }

    private var current: CommandPaletteItem? {
        let results = results
        return results.first { $0.id == selection } ?? results.first
    }

    var body: some View {
        let results = results
        let current = current
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(.secondary)
                TextField("Search", text: $text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { if let current = self.current { choose(current) } }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.downArrow) { move(1); return .handled }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(results) { item in
                            row(item, selected: item.id == current?.id)
                                .id(item.id)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: current?.id) { _, id in if let id { proxy.scrollTo(id) } }
            }
            // Fixed, so the sheet never changes size as the list does.
            .frame(height: 360)
            .overlay { if results.isEmpty { Text("No Results").foregroundStyle(.secondary) } }
        }
        .background {
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .frame(width: 560)
        .noodleSheetSizing()
        .onAppear { focused = true }
        .onChange(of: text) { selection = nil }
    }

    private func row(_ item: CommandPaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            item.icon.frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.caption).foregroundStyle(selected ? AnyShapeStyle(.primary.opacity(0.8)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let shortcut = item.shortcut, let binding = KeyboardBindings.shared.binding(for: shortcut) {
                Text(binding.displayName).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.22) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { choose(item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// From the selection as it is now, not as last drawn: SwiftUI gives every repeat of a held key to the handler of its
    /// first press.
    private func move(_ step: Int) {
        let results = results, current = current
        guard !results.isEmpty else { return }
        let index = current.flatMap { item in results.firstIndex { $0.id == item.id } } ?? 0
        selection = results[min(max(index + step, 0), results.count - 1)].id
    }
}
