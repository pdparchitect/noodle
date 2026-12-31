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

    /// A card in a row. A noodlet may be in Recent, its category and Private at once.
    struct Place: Hashable {
        let section: LibrarySection
        let item: CustomSpace.Member
    }

    @Environment(NoodleStore.self) private var store
    @State private var path: [LibrarySection] = []
    @State private var search = ""
    @FocusState private var searchIsFocused: Bool
    @FocusState private var focused: Place?

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Library")
                .searchable(text: $search, placement: .toolbar, prompt: "Search")
                .searchFocused($searchIsFocused)
                .foldsToolbarSearch()
                .navigationDestination(for: LibrarySection.self) { section in
                    LibraryPage(section: section) { path = [] }.navigationTitle(section.title)
                }
        }
        .toolbar {
            if store.spaceChoices.count > 1 { ToolbarItem(placement: .navigation) { SidebarSpacePicker() } }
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
            results(LibrarySection.found(search, in: store.library))
        } else if shelves.isEmpty {
            ContentUnavailableView("No Noodlets, Computers or Browsers", systemImage: "square.grid.2x2",
                                   description: Text("What your bots make and use shows here."))
        } else {
            rows(shelves)
        }
    }

    private func rows(_ shelves: [(section: LibrarySection, items: [LibraryListing])]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(shelves, id: \.section) { shelf in
                        VStack(alignment: .leading, spacing: 10) {
                            LibraryRowTitle(section: shelf.section, count: shelf.items.count) { path = [shelf.section] }
                                .padding(.horizontal, 20)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 16) {
                                    ForEach(shelf.items) { item in
                                        let place = Place(section: shelf.section, item: item.pin)
                                        LibraryCard(item: item, focused: focused == place)
                                            .frame(width: 220)
                                            .focusable()
                                            .focusEffectDisabled()
                                            .focused($focused, equals: place)
                                            .onKeyPress(keys: [.return, .space]) { _ in
                                                store.openListing(item)
                                                return .handled
                                            }
                                            .id(place)
                                    }
                                }
                                .padding(.horizontal, 20)
                                // Room for the edge of a card with the keyboard.
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .padding(.vertical, 20)
            }
            .onMoveCommand { direction in
                guard let place = focused, let next = Self.step(from: place, direction, in: shelves) else { return }
                // One out of sight is made only once it is scrolled to.
                proxy.scrollTo(next)
                DispatchQueue.main.async { focused = next }
            }
        }
    }

    private func results(_ found: [(title: String, items: [LibraryListing])]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(found, id: \.title) { kind in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(kind.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        LibraryGrid(items: kind.items)
                    }
                }
            }
            .padding(20)
        }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
    }

    /// The card an arrow key moves to: along the row, or to the same place in the row above or below, its last card
    /// where that row is shorter. Nil at an edge.
    static func step(from place: Place, _ direction: MoveCommandDirection,
                     in shelves: [(section: LibrarySection, items: [LibraryListing])]) -> Place? {
        guard let row = shelves.firstIndex(where: { $0.section == place.section }),
              let column = shelves[row].items.firstIndex(where: { $0.pin == place.item }) else { return nil }
        let (nextRow, nextColumn): (Int, Int) = switch direction {
        case .left: (row, column - 1)
        case .right: (row, column + 1)
        case .up: (row - 1, column)
        case .down: (row + 1, column)
        @unknown default: (row, column)
        }
        guard shelves.indices.contains(nextRow) else { return nil }
        let items = shelves[nextRow].items
        let index = nextRow == row ? nextColumn : min(nextColumn, items.count - 1)
        guard items.indices.contains(index) else { return nil }
        return Place(section: shelves[nextRow].section, item: items[index].pin)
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
