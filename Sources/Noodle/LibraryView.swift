// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import BrowserBridge
import HubLink
import NoodleCore
import NoodleRuntime
import NoodleRuntimeSettings
import NoodleSettingsUI
import NoodletRuntime
import NoodleWallpaper
import SwiftUI

extension LibrarySection {
    var symbol: String {
        switch self {
        case .recent: "clock"
        case .category(let name): NoodletManifest.symbol(forCategory: name)
        case .computers: "desktopcomputer"
        case .browsers: "globe"
        case .privates: "lock"
        }
    }

    /// What the shown space holds, by row.
    @MainActor static func shelves(in store: NoodleStore) -> [(section: LibrarySection, items: [LibraryListing])] {
        shelves(store.library, categories: NoodletManifest.knownCategories)
    }
}

/// The Library at the foot of the sidebar when View › Sidebar › Show Library is on: each category of noodlets, then
/// computers and browsers, drawn like the bots and groups above and opening its page in the main window.
struct SidebarLibrary: View {
    static let key = "sidebarShowsLibrary"
    @Environment(NoodleStore.self) private var store
    /// In a list, a section of rows; in the icon grid, pictures under a title.
    let inList: Bool

    var body: some View {
        let shelves = LibrarySection.shelves(in: store)
        if !shelves.isEmpty {
            SidebarSection(title: "Library", icons: !inList) {
                ForEach(shelves, id: \.section) { shelf in
                    let section = shelf.section, count = shelf.items.count
                    if inList {
                        SidebarItemRow(title: section.title, detail: LibrarySection.names(of: shelf.items), timestamp: "\(count)") {
                            LibrarySectionIcon(section: section, size: $0)
                        }
                        .sidebarItemInsets()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(section.title)
                        .accessibilityValue(section.counted(count))
                        .tag(SidebarSelection.library(section))
                    } else {
                        let selected = store.libraryShown == section
                        Button { store.showLibrary(section) } label: {
                            SidebarItemTile(title: section.title, detail: section.counted(count), selected: selected) {
                                LibrarySectionIcon(section: section, size: $0)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }
}

/// A row's symbol, grey on a quiet circle the size of the pictures bots and groups have.
struct LibrarySectionIcon: View {
    let section: LibrarySection
    let size: CGFloat

    var body: some View {
        Image(systemName: section.symbol).font(.system(size: size * 0.4)).foregroundStyle(Color.primary.opacity(0.72))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.09), in: Circle())
            .accessibilityHidden(true)
    }
}

/// View › Sidebar › Show Library.
struct SidebarLibraryToggle: View {
    @AppStorage(SidebarLibrary.key) private var showsLibrary = false

    var body: some View { Toggle("Show Library", isOn: $showsLibrary) }
}

extension NoodleStore {
    /// A copy of a noodlet's preview video on this Mac; nil without one.
    func libraryClip(of item: LibraryListing) async -> URL? {
        if let hub = item.hub { return try? await mirror(withSpaceKey: hub)?.library.clip(of: item.id) }
        guard let noodlet = applets.noodlets.first(where: { $0.noodletID == item.id }), let revision = noodlet.clipRevision else { return nil }
        return try? await NoodletPreview.file(item.id, revision: revision, kind: "mp4") { await self.applets.clip(of: noodlet, from: $0) }
    }
}

/// Keeps the list of noodlets current while the sidebar shows the Library or a pinned noodlet, or something is searched for, and leaves its
/// page when it is turned off.
struct LibraryUpdater: ViewModifier {
    @Environment(NoodleStore.self) private var store
    let shown: Bool
    /// Whether a noodlet may be pinned.
    let pinned: Bool

    private var needed: Bool { shown || pinned || store.showsCommandPalette || store.sidebarSearch != nil }

    func body(content: Content) -> some View {
        content
            .task(id: needed) {
                guard needed, store.connectsServices else { return }
                while !Task.isCancelled {
                    _ = try? await store.applets.listedNoodlets()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            .onChange(of: shown, initial: true) { if !shown { store.closeLibrary() } }
    }
}

extension NoodleStore {
    /// Everything in the Library whatever the space, for the command palette, the noodlets opened last first.
    var paletteLibrary: [CommandPaletteItem] {
        everyLibraryListing.sorted { ($0.openedAt ?? .distantPast) > ($1.openedAt ?? .distantPast) }.map { item in
            let bots = agents.filter { item.bots.contains($0.id) }.map(\.displayName)
            let kind: CommandPaletteKind = switch item.kind {
            case .noodlet: .noodlet
            case .computer: .machine
            case .browser: .browser
            }
            return CommandPaletteItem(id: "library:\(item.hub ?? ""):\(item.id)", kind: kind, title: item.title,
                                      detail: item.kind == .noodlet ? bots.joined(separator: ", ") : item.detail ?? "",
                                      keywords: bots + [item.category, item.detail].compactMap { $0 },
                                      icon: AnyView(LibraryIcon(item: item, size: 24).environment(self))) { self.openListing(item) }
        }
    }

    func openListing(_ item: LibraryListing) {
        Task {
            do { try await open(item) } catch is CancellationError {} catch { errorMessage = error.localizedDescription }
        }
    }
}

/// Something of the Library a search in the sidebar found, which a click opens.
struct LibrarySearchRow: View {
    @Environment(NoodleStore.self) private var store
    let item: LibraryListing

    var body: some View {
        SidebarFoundRow(title: item.title, open: { store.openListing(item) }) { LibraryIcon(item: item, size: $0) }
            .contextMenu { LibraryMenu(item: item) }
    }
}

/// A pinned noodlet, computer or browser in the sidebar, drawn like the bots and groups beside it.
struct LibraryPin: View {
    let item: LibraryListing
    var isTile = false

    private var detail: String {
        if let detail = item.detail, !detail.isEmpty { return detail }
        return switch item.kind {
        case .noodlet: "Noodlet"
        case .computer: "Computer"
        case .browser: "Browser"
        }
    }

    var body: some View {
        if isTile {
            SidebarItemTile(title: item.title, detail: detail) { LibraryIcon(item: item, size: $0) }
        } else {
            SidebarItemRow(title: item.title, detail: detail) { LibraryIcon(item: item, size: $0) }.sidebarItemInsets()
        }
    }
}

/// The menu of something in the Library, wherever it is shown.
struct LibraryMenu: View {
    @Environment(NoodleStore.self) private var store
    let item: LibraryListing

    var body: some View {
        Button("Open") { store.openListing(item) }
        Divider()
        if store.isPinned(item.pin) {
            Button("Unpin") { store.setPinned(false, item.pin) }
        } else {
            Button("Pin") { store.setPinned(true, item.pin) }
        }
    }
}

/// One row of the Library as cards, in the main window or the Library's own.
struct LibraryPage: View {
    @Environment(NoodleStore.self) private var store
    let section: LibrarySection
    /// Leaves the page once the row is gone; the main window goes back to its conversation.
    var leave: (() -> Void)?
    @State private var search = ""

    var body: some View {
        let items = LibrarySection.shelves(in: store).first { $0.section == section }?.items
        let found = items?.filter { search.isEmpty || SearchQuery.matches(search, [$0.title, $0.detail]) } ?? []
        Group {
            if leave != nil {
                LibraryWindow.Cards(groups: [(.section(section), found)])
            } else {
                ScrollView {
                    LibraryGrid(items: found) { LibraryCard(item: $0) }.padding(20)
                }
            }
        }
        .overlay { if found.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, placement: .toolbar, prompt: "Search \(section.title)")
        .foldsToolbarSearch()
        .toolbar {
            ToolbarSpacer(.flexible)
            DefaultToolbarItem(kind: .search, placement: .automatic)
        }
        // Its last one went, or another space holds none.
        .onChange(of: items == nil, initial: true) { _, gone in if gone { if let leave { leave() } else { store.closeLibrary() } } }
        .onChange(of: section) { search = "" }
    }
}

enum LibraryGridLayout {
    static let minimum: CGFloat = 200
    static let spacing: CGFloat = 18

    static func columns(in width: CGFloat) -> Int {
        max(1, Int((width + spacing) / (minimum + spacing)))
    }
}

struct LibraryGrid<Card: View>: View {
    let items: [LibraryListing]
    let card: (LibraryListing) -> Card

    var body: some View {
        let column = GridItem(.adaptive(minimum: LibraryGridLayout.minimum, maximum: 340), spacing: LibraryGridLayout.spacing)
        LazyVGrid(columns: [column], spacing: LibraryGridLayout.spacing) {
            ForEach(items, id: \.pin) { item in card(item) }
        }
    }
}

/// Browser cards use only the saved profile. A Hub's browser and a local one can have the same ID.
struct LibraryBrowserProfile {
    let icon: IconAppearance
    let summary: String?
    let caption: String?

    init(_ item: LibraryListing, local: [RemoteBrowser], hub: [LinkBrowser]) {
        let description: String?
        if item.hub != nil {
            let browser = hub.first { $0.id == item.id }
            icon = IconAppearance(symbol: browser?.symbol, colour: browser?.colour ?? 0, image: browser?.icon)
            description = browser?.description
        } else {
            let browser = local.first { $0.id == item.id }
            icon = IconAppearance(symbol: browser?.symbol, colour: browser?.colour ?? 0, image: browser?.icon)
            description = browser?.description
        }
        let firstLine = description?.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces)
        summary = firstLine == item.detail ? nil : firstLine
        caption = summary ?? item.detail
    }
}

private extension NoodleStore {
    func browserProfile(for item: LibraryListing) -> LibraryBrowserProfile {
        LibraryBrowserProfile(item, local: browsers.registry.browsers,
                              hub: item.hub.flatMap { mirror(withSpaceKey: $0)?.browsers } ?? [])
    }
}

struct LibraryBrowserPreview: View {
    let icon: IconAppearance
    let caption: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    /// Keep even the lightest yellow dark enough for white, and the deepest indigo light enough for black.
    static func background(_ colour: Int, in scheme: ColorScheme) -> some View {
        LinearGradient(colors: IconPalette.gradients[IconPalette.clamped(colour)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(scheme == .dark ? Color.black.opacity(0.62) : Color.white.opacity(0.54))
    }

    var body: some View {
        Self.background(icon.iconColour, in: scheme)
            .overlay {
                VStack(spacing: 7) {
                    if let data = icon.iconImage, let image = IconImage.thumbnail(data, pixels: Int(42 * scale)) {
                        Image(decorative: image, scale: scale).resizable().scaledToFill().frame(width: 42, height: 42).clipShape(Circle())
                    } else {
                        Image(systemName: icon.iconSymbol ?? "globe")
                            .font(.system(size: 30, weight: .medium)).symbolRenderingMode(.monochrome)
                            .frame(height: 42)
                    }
                    if let caption {
                        Text(caption).font(.system(size: 12, weight: .medium)).lineLimit(1).help(caption)
                    }
                }
                .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                .padding(.horizontal, 12)
            }
    }
}

struct LibraryCard: View {
    @Environment(NoodleStore.self) private var store
    let item: LibraryListing
    /// Only the separate Library window drives focus. The profile buttons keep their own keyboard actions.
    var keyboard: (focus: FocusState<LibraryWindow.Place?>.Binding, place: LibraryWindow.Place)?
    private var focused: Bool { keyboard.map { $0.focus.wrappedValue == $0.place } ?? false }
    @State private var picture: NSImage?
    @State private var hovered = false
    /// Its preview video, played in place of its picture while the pointer rests on it.
    @State private var clip: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var button: some View {
        let browser = item.kind == .browser ? store.browserProfile(for: item) : nil
        return Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                Color.primary.opacity(0.05)
                    .frame(height: item.kind == .browser ? 96 : 130)
                    .overlay {
                        if let browser {
                            LibraryBrowserPreview(icon: browser.icon, caption: browser.caption)
                        } else if let picture {
                            Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                        } else { LibraryIcon(item: item, size: 56) }
                    }
                    // Clicks are the card's.
                    .overlay { if let clip { ClipView(url: clip).allowsHitTesting(false).accessibilityHidden(true) } }
                    .clipped()
                HStack(spacing: 8) {
                    if browser == nil, picture != nil { LibraryIcon(item: item, size: 22) }
                    Text(item.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).help(item.title)
                    Spacer(minLength: 0)
                    // The Hub name is already in the preview if the browser has no description.
                    if item.kind == .computer || browser?.summary != nil, let detail = item.detail {
                        Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    // Room for the pictures, which are buttons of their own over the card's.
                    bots.hidden()
                }
                .frame(height: 24)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(focused ? Color.accentColor : Color.primary.opacity(hovered ? 0.25 : 0.1), lineWidth: focused ? 2.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(for: item, summary: browser?.summary))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    }

    static func label(for item: LibraryListing, summary: String? = nil) -> String {
        let kind = switch item.kind {
        case .noodlet: "noodlet"
        case .computer: "computer"
        case .browser: "browser"
        }
        return [item.title, kind, summary, item.detail].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        Group {
            if let keyboard {
                button
                    .focusable()
                    .focusEffectDisabled()
                    .focused(keyboard.focus, equals: keyboard.place)
                    .onKeyPress(keys: [.return, .space]) { _ in
                        open()
                        return .handled
                    }
            } else {
                button
            }
        }
        .overlay(alignment: .bottomTrailing) { bots.frame(height: 24).padding(.horizontal, 12).padding(.vertical, 9) }
        .onHover { hovered = $0 }
        .task(id: hovered) {
            clip = nil
            // Only where the pointer rests, not on every card it crosses.
            guard hovered, !reduceMotion, item.kind == .noodlet, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            let copy = await store.libraryClip(of: item)
            if !Task.isCancelled { clip = copy }
        }
        .contextMenu { LibraryMenu(item: item) }
        .task(id: item.id) {
            // Only a preview its bot presented; without one the card shows the icon.
            if item.kind == .computer { return await loadScreen() }
            guard item.kind == .noodlet else { return }
            if let hub = item.hub { return picture = await store.mirror(withSpaceKey: hub)?.library.picture(of: item.id).flatMap(NSImage.init(data:)) }
            guard store.connectsServices else { return }
            picture = try? await NoodletAttachmentCard.load(NoodletLink.url(for: item.id), from: store.applets, presentedOnly: true).image
        }
    }

    private func open() { store.openListing(item) }

    /// What was last on a computer's screen.
    private func loadScreen() async {
        if let hub = item.hub {
            await store.mirror(withSpaceKey: hub)?.pairing.screen(ofComputer: item.id) { picture = NSImage(data: $0) }
        } else if store.connectsServices {
            await store.computers.screen(of: item.id) { picture = NSImage(data: $0) }
        }
    }

    /// The bots that made it or use it, each picture opening its profile; past three, the rest as a number.
    @ViewBuilder private var bots: some View {
        let bots = store.agents.filter { item.bots.contains($0.id) }
        if !bots.isEmpty {
            HStack(spacing: 4) {
                HStack(spacing: -6) { ForEach(bots.prefix(3)) { AgentProfileButton(agent: $0, size: 22) } }
                if bots.count > 3 {
                    Text("+\(bots.count - 3)").font(.system(size: 11)).foregroundStyle(.secondary)
                        .help(bots.dropFirst(3).map(\.displayName).formatted(.list(type: .and)))
                }
            }
            .fixedSize()
        }
    }
}

/// A noodlet's icon, or a computer's or browser's picture, wherever it is kept.
struct LibraryIcon: View {
    @Environment(NoodleStore.self) private var store
    let item: LibraryListing
    let size: CGFloat

    var body: some View {
        let mirror = item.hub.flatMap { store.mirror(withSpaceKey: $0) }
        switch item.kind {
        case .noodlet:
            let manifest = item.hub == nil ? store.applets.noodlets.first { $0.noodletID == item.id }?.manifest
                : mirror?.library.noodlets.first { $0.id == item.id }.flatMap { try? JSONDecoder().decode(NoodletManifest.self, from: $0.manifest) }
            if let manifest {
                NoodletIcon(manifest, package: nil, size: size)
            } else {
                Image(systemName: "square.grid.2x2").font(.system(size: size * 0.6)).foregroundStyle(.secondary)
            }
        case .computer:
            if let kept = mirror?.computers.first(where: { $0.id == item.id }) {
                avatar(kept.name, kept.symbol, kept.colour, kept.icon, size)
            } else if let own = store.computers.registry.computers.first(where: { $0.id == item.id }) {
                avatar(own.name, own.symbol, own.colour, own.icon, size)
            }
        case .browser:
            IconBadge(appearance: store.browserProfile(for: item).icon.clampingColour(), symbol: "globe", size: size)
        }
    }

    private func avatar(_ name: String, _ symbol: String, _ colour: Int, _ icon: Data?, _ size: CGFloat) -> some View {
        CompanionAssignmentAvatar(item: CompanionAssignmentItem(id: item.id, name: name, state: "", symbol: symbol, colour: colour, icon: icon), size: size)
    }
}
