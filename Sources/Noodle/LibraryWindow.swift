// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleCore
import NoodleRuntimeSettings
import SwiftUI

/// Window › Library.
struct LibraryMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Library") { openWindow(id: LibraryWindow.windowID) }
            .appShortcut(.showLibrary)
    }
}

struct LibraryWindowScene: Scene {
    let store: NoodleStore

    var body: some Scene {
        Window("Library", id: LibraryWindow.windowID) {
            LibraryWindow().environment(store)
        }
        .defaultSize(width: 980, height: 720)
        .windowResizability(.contentMinSize)
        // Opened from the Window menu, beside Tasks.
        .commandsRemoved()
    }
}

/// The Library window, so ⌘F searches it while it is in front rather than the conversations, and its list of
/// noodlets is kept current only while it can be seen.
@MainActor enum LibraryWindowTracker {
    static weak var window: NSWindow?
    static var isKey: Bool { window?.isKeyWindow == true }
}

extension Notification.Name {
    static let focusLibrarySearch = Notification.Name("Noodle.focusLibrarySearch")
}

/// All the shown space holds of the Library, whether or not the sidebar shows it: each category a row of cards under
/// its title, which opens the category's page. A search shows what it finds in every category.
struct LibraryWindow: View {
    static let windowID = "library"

    @Environment(NoodleStore.self) private var store
    @State private var path: [LibrarySection] = []
    @State private var search = ""
    @FocusState private var searchIsFocused: Bool

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Library")
                .searchable(text: $search, placement: .toolbar, prompt: "Search")
                .searchFocused($searchIsFocused)
                .foldsToolbarSearch()
                .navigationDestination(for: LibrarySection.self) { section in
                    LibraryPage(section: section) { path = [] }.navigationTitle("Library")
                }
        }
        .toolbar {
            let choices = store.spaceChoices
            if choices.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Picker("Space", selection: Binding(get: { store.shownSpace }, set: { store.show($0) })) {
                        ForEach(choices, id: \.choice) { entry in
                            Text(entry.title).tag(entry.choice)
                        }
                    }
                    .pickerStyle(.menu)
                    .padding(.horizontal, 6)
                    .help("Space")
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .onReceive(NotificationCenter.default.publisher(for: .focusLibrarySearch)) { _ in
            path = []
            searchIsFocused = true
        }
        .background(LibraryWindowProbe())
        .task {
            guard store.connectsServices else { return }
            while !Task.isCancelled {
                if LibraryWindowTracker.window?.isVisible != false { _ = try? await store.applets.listedNoodlets() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    @ViewBuilder private var content: some View {
        let shelves = LibrarySection.shelves(in: store)
        if let search = ConversationSearch(search) {
            let found = LibrarySection.found(search, in: store.library)
            Cards(groups: found.map { (.results($0.title), $0.items) })
                .overlay { if found.isEmpty { ContentUnavailableView.search(text: self.search) } }
        } else if shelves.isEmpty {
            ContentUnavailableView("No Noodlets, Computers or Browsers", systemImage: "square.grid.2x2",
                                   description: Text("What your bots make and use shows here."))
                .navigationSubtitle(Self.subtitle([]))
        } else {
            Cards(groups: shelves.map { (.section($0.section), $0.items) }) { path = [$0] }
        }
    }

    enum Group: Hashable {
        case section(LibrarySection)
        case results(String)

        var title: String {
            switch self {
            case .section(let section): section.title
            case .results(let title): title
            }
        }
    }

    /// A noodlet may be in Recent, its category and Private at once.
    struct Place: Hashable {
        let group: Group
        let item: CustomSpace.Member
    }

    /// Count each card once even when it also appears in Recent or Private.
    static func subtitle(_ groups: [(group: Group, items: [LibraryListing])]) -> String {
        let count = Set(groups.lazy.flatMap { $0.items }.map(\.pin)).count
        return count == 1 ? "1 item" : "\(count) items"
    }

    /// The same keyboard navigation for the shelves, a category page and all the kinds of search results together.
    struct Cards: View {
        let groups: [(group: Group, items: [LibraryListing])]
        var open: ((LibrarySection) -> Void)?
        @FocusState private var focused: Place?
        @State private var pending: Place?
        @State private var columns = 1

        private struct NavigationState: Equatable {
            let rows: [[Place]]
            let focused: Place?
        }

        var body: some View {
            let rows = LibraryWindow.rows(groups, columns: open == nil ? columns : nil)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        ForEach(groups, id: \.group) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                if case .section(let section) = group.group, let open {
                                    LibraryRowTitle(section: section, count: group.items.count) { open(section) }
                                        .padding(.horizontal, 20)
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        LazyHStack(spacing: 16) {
                                            ForEach(group.items, id: \.pin) { item in
                                                card(item, in: group.group).frame(width: 220)
                                            }
                                        }
                                        .padding(.vertical, 2)
                                    }
                                    .contentMargins(.horizontal, 20, for: .scrollContent)
                                } else {
                                    Text(group.group.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                                    LibraryGrid(items: group.items) { card($0, in: group.group) }
                                        .onGeometryChange(for: Int.self) { LibraryGridLayout.columns(in: $0.size.width) }
                                            action: { columns = $0 }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, open == nil ? 20 : 0)
                }
                .contentMargins(.vertical, 20, for: .scrollContent)
                .onMoveCommand { direction in
                    guard let source = focused, let next = step(from: pending ?? source, direction, in: rows) else { return }
                    // A lazy stack creates an offscreen card only after scrolling to it.
                    pending = next
                    proxy.scrollTo(next)
                    DispatchQueue.main.async {
                        guard pending == next, focused == source else { return }
                        pending = nil
                        focused = next
                    }
                }
                // Removing a card can clear its focus in the same update. Read both old values together.
                .onChange(of: NavigationState(rows: rows, focused: focused)) { old, new in
                    pending = nil
                    guard old.rows != new.rows, new.focused == nil || new.focused == old.focused,
                          let next = replacement(for: old.focused, from: old.rows, to: new.rows) else { return }
                    proxy.scrollTo(next)
                    focused = next
                }
                .onReceive(NotificationCenter.default.publisher(for: .focusLibrarySearch)) { _ in pending = nil }
                .onDisappear { pending = nil }
            }
            .navigationSubtitle(LibraryWindow.subtitle(groups))
        }

        private func card(_ item: LibraryListing, in group: Group) -> some View {
            let place = Place(group: group, item: item.pin)
            return LibraryCard(item: item, keyboard: ($focused, place)).id(place)
        }
    }

    /// A shelf stays on one line. Each grid starts on a fresh line, even after an incomplete row.
    static func rows(_ groups: [(group: Group, items: [LibraryListing])], columns: Int?) -> [[Place]] {
        groups.flatMap { group -> [[Place]] in
            let width = max(1, columns ?? group.items.count)
            return stride(from: 0, to: group.items.count, by: width).map { start in
                group.items[start...].prefix(width).map { Place(group: group.group, item: $0.pin) }
            }
        }
    }

    /// Keep the slot in the group, falling back to its last card. If the whole group went, prefer the nearest
    /// surviving row below on a tie. A refresh must never move focus from another control.
    static func replacement(for place: Place?, from old: [[Place]], to new: [[Place]]) -> Place? {
        guard let place, !new.isEmpty, !new.contains(where: { $0.contains(place) }),
              let row = old.firstIndex(where: { $0.contains(place) }), let column = old[row].firstIndex(of: place) else { return nil }
        let group = new.filter { $0.first?.group == place.group }.flatMap { $0 }
        if !group.isEmpty {
            let offset = old[..<row].filter { $0.first?.group == place.group }.reduce(0) { $0 + $1.count }
            return group[min(offset + column, group.count - 1)]
        }
        for distance in 1..<old.count {
            for index in [row + distance, row - distance] where old.indices.contains(index) {
                let sameGroup = new.filter { $0.first?.group == old[index].first?.group }
                if let nearest = index > row ? sameGroup.first : sameGroup.last {
                    return nearest[min(column, nearest.count - 1)]
                }
            }
        }
        let nearest = new[min(row, new.count - 1)]
        return nearest[min(column, nearest.count - 1)]
    }

    /// Left and right stop at the edges. Up and down clamp to the last card in a shorter row.
    static func step(from place: Place, _ direction: MoveCommandDirection, in rows: [[Place]]) -> Place? {
        guard let row = rows.firstIndex(where: { $0.contains(place) }),
              let column = rows[row].firstIndex(of: place) else { return nil }
        let (nextRow, nextColumn): (Int, Int) = switch direction {
        case .left: (row, column - 1)
        case .right: (row, column + 1)
        case .up: (row - 1, column)
        case .down: (row + 1, column)
        @unknown default: (row, column)
        }
        guard rows.indices.contains(nextRow) else { return nil }
        let items = rows[nextRow]
        let index = nextRow == row ? nextColumn : min(nextColumn, items.count - 1)
        return items.indices.contains(index) ? items[index] : nil
    }
}

/// A row's symbol, name and number; a click opens its page.
private struct LibraryRowTitle: View {
    let section: LibrarySection
    let count: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: section.symbol).foregroundStyle(.secondary)
                Text(section.title)
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .font(.title3.weight(.semibold))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(section.title)
        .accessibilityValue(section.counted(count))
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityAction(.default, open)
        .help("Show All")
    }
}

/// Records the Library window for `LibraryWindowTracker`.
private struct LibraryWindowProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { LibraryWindowTracker.window = window }
        }
    }
}
