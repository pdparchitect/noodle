// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodletRuntime
import SwiftUI

/// A noodlet, computer or browser of the person's, on the Hub that keeps it.
struct LibraryItem: Identifiable {
    let chats: HubChats
    let listing: LibraryListing

    var id: CustomSpace.Member { listing.pin }

    static func ordered(_ a: LibraryListing, _ b: LibraryListing) -> Bool {
        let (left, right) = (a.openedAt ?? .distantPast, b.openedAt ?? .distantPast)
        return left == right ? a.title.localizedStandardCompare(b.title) == .orderedAscending : left > right
    }

    var controllerNote: String? { listing.gameWithoutController ? ControllerNote.text : nil }

    @MainActor var controllerSupportBot: LinkBot? {
        guard let author = listing.controllerSupportAuthor, chats.isConnected,
              let bot = chats.agent(author), bot.archivedAt == nil, bot.pause == nil,
              !chats.isSuspended(bot) else { return nil }
        switch chats.phase(of: bot) {
        case .ready, .working, nil: return bot
        case .starting, .offline, .failed: return nil
        }
    }

    /// A menu can outlive its game, its maker or the connection to the Hub.
    @MainActor func prepareControllerSupportRequest(for conversation: UUID, in library: [LibraryItem]) -> ChatLink? {
        guard let current = library.first(where: { $0.chats === chats && $0.id == id }),
              let bot = current.controllerSupportBot, bot.id == listing.controllerSupportAuthor,
              bot.conversationID == conversation else { return nil }
        chats.setDraft(current.listing.addingControllerSupportRequest(to: chats.draft(for: bot)), for: bot)
        return ChatLink(hub: CurrentHub.name(of: chats.pairing), thread: bot.id)
    }

    /// What opens it.
    @MainActor var streamOnly: Bool { listing.kind == .noodlet && chats.library.streamsOnly(listing.id) }

    @MainActor var live: LiveItem {
        let (item, kind): (LinkItem, LinkAttachment.LiveKind) = switch listing.kind {
        case .noodlet: (.noodlet(listing.id), .noodlet)
        case .computer: (.computer(listing.id), .computer)
        case .browser: (.browser(listing.id), .browser)
        }
        return LiveItem(source: .own(item), kind: kind, title: listing.title, symbol: listing.symbol, streamOnly: streamOnly)
    }

    /// The Library's rows that hold any of `items`, in order.
    static func shelves(_ items: [LibraryItem]) -> [(section: LibrarySection, items: [LibraryItem])] {
        let byID = Dictionary(items.map { ($0.id, $0) }) { first, _ in first }
        return LibrarySection.shelves(items.map(\.listing), categories: NoodletManifest.knownCategories).map { shelf in
            (section: shelf.section, items: shelf.items.compactMap { byID[$0.pin] })
        }
    }

    /// Says what it is beside a bot or group.
    var line: String {
        switch listing.kind {
        case .noodlet: "Noodlet"
        case .computer: "Computer"
        case .browser: "Browser"
        }
    }
}

extension LibraryListing {
    var symbol: String {
        switch kind {
        case .noodlet: "square.grid.2x2"
        case .computer: "desktopcomputer"
        case .browser: "globe"
        }
    }
}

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
}

extension HubChats {
    /// Everything these Hubs keep for the person, the noodlets opened last first.
    static func library(of hubs: [HubChats]) -> [LibraryItem] {
        hubs.flatMap { hub in
            hub.library.listings(computers: hub.computers, browsers: hub.browsers) { $0 }.map { LibraryItem(chats: hub, listing: $0) }
        }.sorted { LibraryItem.ordered($0.listing, $1.listing) }
    }

    /// What the shown space holds of it, as on the Mac.
    static func library(in spaces: Spaces, of hubs: [HubChats]) -> [LibraryItem] {
        let items = library(of: hubs)
        let bots = threads(in: spaces, of: hubs).flatMap { _, thread in
            switch thread {
            case .bot(let bot): [bot.id]
            case .group(let group): group.draft.botIDs
            }
        }
        let held = Set(spaces.library(items.map(\.listing), bots: Set(bots)).map(\.pin))
        return items.filter { held.contains($0.id) }
    }

    func names(of bots: Set<UUID>) -> String {
        agents.filter { bots.contains($0.id) }.map(\.draft.name).joined(separator: ", ")
    }

    /// One of the person's own noodlets with its preview picture.
    func fetched(_ item: LiveItem) async -> LiveItem {
        guard case .own(.noodlet(let id)) = item.source else { return item }
        var fetched = item
        fetched.image = await LibraryPictures.shared.picture(id, in: library)
        return fetched
    }
}

/// What the person pinned, in the order shown: a bot or group, or something from the Library.
enum HomePin<Row>: Identifiable {
    case conversation(CustomSpace.Member, Row), item(LibraryItem)

    var id: CustomSpace.Member {
        switch self {
        case .conversation(let member, _): member
        case .item(let item): item.id
        }
    }

    /// The pins this phone can show, in their order.
    static func resolved(_ pins: [CustomSpace.Member], rows: [(CustomSpace.Member, Row)], library: @autoclosure () -> [LibraryItem]) -> [Self] {
        let known = Dictionary(rows) { first, _ in first }
        // The Library is asked only for pins that are no conversation.
        let items = pins.allSatisfy { known[$0] != nil } ? [:] : Dictionary(library().map { ($0.id, $0) }) { first, _ in first }
        return pins.compactMap { pin in known[pin].map { .conversation(pin, $0) } ?? items[pin].map { .item($0) } }
    }
}

/// Actions available both in the Library and on its pins and search results.
struct LibraryActions {
    let askForControllerSupport: (LibraryItem, UUID) -> Void
    var destinations: [HubChats] = []
    var openChat: ((HubChats, UUID) -> Void)?
    var share: (LibraryItem) -> Void = { _ in }
    var isPinned: (CustomSpace.Member) -> Bool = { _ in false }
    var setPinned: (Bool, CustomSpace.Member) -> Void = { _, _ in }
}

/// Opens something from the Library over the whole screen.
struct LibraryItemScreen: View {
    let item: LibraryItem
    /// The noodlets beside it.
    var beside: [LibraryItem] = []

    var body: some View {
        switch item.listing.kind {
        case .noodlet:
            // The menu over it switches among noodlets of the same Hub.
            let others = beside.filter { $0.listing.kind == .noodlet && $0.chats === item.chats }
            NoodletPlayer(chats: item.chats, choices: (others.contains { $0.id == item.id } ? others : [item]).map { $0.live }, playing: item.live) {
                await item.chats.fetched($0)
            }
        case .computer: ComputerScreen(chats: item.chats, id: item.listing.id, name: item.listing.title)
        case .browser: LiveSurfaceScreen(chats: item.chats, item: item.live)
        }
    }
}

/// A noodlet's icon, or a computer's or browser's picture.
struct LibraryIcon: View {
    let item: LibraryItem
    let size: CGFloat

    var body: some View {
        let id = item.listing.id
        switch item.listing.kind {
        case .noodlet:
            let manifest = item.chats.library.noodlets.first { $0.id == id }.flatMap { try? JSONDecoder().decode(NoodletManifest.self, from: $0.manifest) }
            if let manifest {
                NoodletIcon(manifest, package: nil, size: size)
            } else {
                Image(systemName: item.listing.symbol).font(.system(size: size * 0.6)).foregroundStyle(.secondary).frame(width: size, height: size)
            }
        case .computer:
            if let computer = item.chats.computers.first(where: { $0.id == id }) { avatar(computer.name, computer.symbol, computer.colour, computer.icon) }
        case .browser:
            if let browser = item.chats.browsers.first(where: { $0.id == id }) { avatar(browser.name, browser.symbol, browser.colour, browser.icon) }
        }
    }

    private func avatar(_ name: String, _ symbol: String, _ colour: Int, _ icon: Data?) -> some View {
        AgentAvatar(draft: LinkBotDraft(name: name, provider: "", avatarSymbolName: symbol, avatarColorIndex: colour, avatarImageData: icon), size: size)
    }
}

/// The same menu wherever an item appears.
struct LibraryMenu: View {
    let item: LibraryItem
    let actions: LibraryActions
    let open: () -> Void

    var body: some View {
        if let note = item.controllerNote {
            Button {} label: { Label(note, systemImage: "gamecontroller") }.disabled(true)
            if let bot = item.controllerSupportBot {
                Button { actions.askForControllerSupport(item, bot.conversationID) } label: {
                    Label("Ask for Controller Support", systemImage: "bubble.left")
                }
            }
            Divider()
        }
        Button(action: open) { Label("Open", systemImage: "arrow.up.forward.app") }
        if let title = item.sharingAction {
            Button(title, systemImage: "person.2.badge.plus") { actions.share(item) }
        }
        if actions.isPinned(item.id) {
            Button { actions.setPinned(false, item.id) } label: { Label("Unpin", systemImage: "pin.slash.fill") }
        } else {
            Button { actions.setPinned(true, item.id) } label: { Label("Pin", systemImage: "pin.fill") }
        }
    }
}

/// Something of the Library a search found.
struct LibraryRow: View {
    let item: LibraryItem

    var body: some View {
        HStack(spacing: 12) {
            LibraryIcon(item: item, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.listing.title).font(.headline).lineLimit(1)
                Text(item.listing.detail ?? item.chats.names(of: item.listing.bots)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityValue(item.controllerNote ?? "")
    }
}

/// The Library's rows in the list of chats, when Settings › Conversation List › Show Library is on.
enum LibraryInChats {
    static let key = "chatsShowLibrary"
}

/// A row's symbol, grey on a quiet circle the size of the pictures bots and groups have, as on the Mac.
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

/// One of the Library's rows in the icon view, drawn like the bots and groups above it.
struct LibrarySectionTile: View {
    let section: LibrarySection
    let count: Int

    var body: some View {
        VStack(spacing: 4) {
            LibrarySectionIcon(section: section, size: 60).padding(.top, 4)
            Text(section.title).font(.footnote.weight(.semibold)).lineLimit(1)
            Text(section.counted(count)).font(.caption2).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// One of the Library's rows in the list, drawn like a chat: what is in it, opened last first, on its second line.
struct LibrarySectionRow: View {
    let section: LibrarySection
    let items: [LibraryItem]

    var body: some View {
        HStack(spacing: 12) {
            LibrarySectionIcon(section: section, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(section.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text("\(items.count)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(LibrarySection.names(of: items.map(\.listing))).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(section.title)
        .accessibilityValue(section.counted(items.count))
        .accessibilityAddTraits(.isButton)
    }
}

struct LibraryProgress: View {
    let hubs: [HubChats]

    var body: some View {
        ForEach(hubs, id: \.pairing.directory) { hub in
            HStack {
                ProgressView().controlSize(.small)
                Text("Loading \(hub.pairing.hubName)…").font(.callout)
            }
        }
    }
}

/// The noodlets, computers and browsers of the space shown: a row of cards for each kind, whose title opens them all.
struct LibraryScreen: View {
    let title: String
    let items: [LibraryItem]
    let hubs: [HubChats]
    @State private var sharing: LibraryItem?
    private var waiting: [HubChats] { hubs.filter(\.loadingLibrary) }
    private let originalActions: LibraryActions
    private var actions: LibraryActions {
        var result = originalActions
        result.share = { sharing = $0 }
        if let opener {
            result.openChat = { hub, thread in
                dismiss()
                opener.fromSheet(hub, thread, .library(path.last, search))
            }
        }
        return result
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openThread) private var opener
    @State private var search: String
    @Environment(\.floatingPlayer) private var player
    @State private var opening: LibraryItem?
    /// The row whose page is open.
    @State private var path: [LibrarySection]

    /// Opens on the page of `section`, or on all rows.
    init(title: String, items: [LibraryItem], hubs: [HubChats], actions: LibraryActions, section: LibrarySection? = nil, search: String = "") {
        self.title = title
        self.items = items
        self.hubs = hubs
        self.originalActions = actions
        _search = State(initialValue: search)
        _path = State(initialValue: section.map { [$0] } ?? [])
    }

    private var shelves: [(section: LibrarySection, items: [LibraryItem])] { LibraryItem.shelves(items) }

    private var found: [LibraryItem]? {
        ConversationSearch(search).map { search in items.filter { search.matches($0.listing.title) } }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let found { LibraryGrid(items: found, actions: actions) { opening = $0 } } else { rows }
            }
            .overlay {
                if found?.isEmpty == true {
                    ContentUnavailableView.search(text: search)
                } else if items.isEmpty {
                    if waiting.isEmpty { ContentUnavailableView("No Noodlets, Computers or Browsers", systemImage: "square.grid.2x2") }
                }
            }
            .searchField(text: $search)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { done }
            .navigationDestination(for: LibrarySection.self) { section in
                LibraryGrid(items: shelves.first { $0.section == section }?.items ?? [], actions: actions) { opening = $0 }
                    .navigationTitle(section.title)
                    .toolbar { done }
            }
        }
        .sheet(item: $sharing) { item in item.sharingSheet(hubs: originalActions.destinations) { sharing = nil } }
        .task { try? await LibrarySync.together(hubs.map { hub in { await hub.ensureLibrary() } }) }
        .onChange(of: opening?.id) {
            guard let item = opening else { return }
            dismiss()
            let back = opener.map { opener in { [section = path.last, search] in opener.library(section, search) } }
            player?.open(item.chats, item.live, back: back) { LibraryItemScreen(item: item, beside: items) }
        }
    }

    /// Closes Library from a category too, which may be the page it opened on.
    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
    }

    private var rows: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                LibraryProgress(hubs: waiting)
                ForEach(shelves, id: \.section) { shelf in
                    VStack(alignment: .leading, spacing: 10) {
                        NavigationLink(value: shelf.section) {
                            HStack(spacing: 6) {
                                Image(systemName: shelf.section.symbol).foregroundStyle(.secondary)
                                Text(shelf.section.title).foregroundStyle(.primary)
                                Text("\(shelf.items.count)").foregroundStyle(.secondary).monospacedDigit()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .font(.headline)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                        .accessibilityAddTraits(.isHeader)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(shelf.items) { item in
                                    LibraryCard(item: item, actions: actions) { opening = item }.frame(width: 200)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.vertical, 16)
        }
    }
}

private struct LibraryGrid: View {
    let items: [LibraryItem]
    let actions: LibraryActions
    let open: (LibraryItem) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 280), spacing: 12)], spacing: 12) {
                ForEach(items) { item in LibraryCard(item: item, actions: actions) { open(item) } }
            }
            .padding(16)
        }
    }
}

/// A noodlet's preview picture over its name, or a computer or browser. Holding a noodlet plays its preview video.
private struct LibraryCard: View {
    let item: LibraryItem
    let actions: LibraryActions
    let open: () -> Void
    @State private var picture: Data?
    @State private var profile: LinkBot?

    private var image: UIImage? { item.streamOnly ? nil : picture.flatMap { DecodedImages.picture($0) } }

    var body: some View {
        let bots = item.chats.agents.filter { item.listing.bots.contains($0.id) }
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .overlay {
                        if let image { Image(uiImage: image).resizable().scaledToFill() } else { LibraryIcon(item: item, size: 56) }
                    }
                    .clipped()
                HStack(spacing: 8) {
                    if image != nil { LibraryIcon(item: item, size: 22) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.listing.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if item.listing.kind == .noodlet, let owner = item.listing.detail {
                            Text(owner).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if !bots.isEmpty {
                        Color.clear.frame(width: CGFloat(min(3, bots.count)) * 28, height: 24)
                    }
                }
                .padding(10)
            }
            .background(.fill.quaternary)
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.listing.title, item.listing.detail ?? bots.map(\.draft.name).joined(separator: ", "),
                             item.controllerNote ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 0) {
                ForEach(bots.prefix(3)) { bot in
                    Button { profile = bot } label: {
                        AgentAvatar(face: BotFace(bot), size: 24)
                            .frame(width: 28, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show profile for \(bot.name)")
                }
            }
            .padding(.trailing, 8)
        }
        .modifier(AgentProfileSheet(chats: item.chats, profile: $profile, open: { actions.openChat?(item.chats, $0) }))
        .overlay(alignment: .topTrailing) {
            if let title = item.sharingAction {
                Button(title, systemImage: "person.2.badge.plus") { actions.share(item) }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).padding(6)
            }
        }
        .contextMenu { LibraryMenu(item: item, actions: actions, open: open) } preview: { LibraryPeek(item: item, picture: image) }
        .task(id: item.id) {
            switch item.listing.kind {
            case .noodlet: picture = await LibraryPictures.shared.picture(item.listing.id, in: item.chats.library)
            case .computer: await item.chats.pairing.screen(ofComputer: item.listing.id) { picture = $0 }
            case .browser: break
            }
        }
    }
}

/// What holding a card shows over its menu: the noodlet's preview, moving where it has a video.
struct LibraryPeek: View {
    let item: LibraryItem
    let picture: UIImage?
    @State private var clip: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Nearly as wide as the window, in the picture's own shape, with room left for the menu.
    static func size(of picture: CGSize?, in window: CGSize) -> CGSize {
        let width = min(window.width - 32, 640), shape = picture.flatMap { $0.width > 0 ? $0.height / $0.width : nil } ?? 0.625
        let height = min(width * min(max(shape, 0.5), 1.5), window.height * 0.55)
        return CGSize(width: width, height: height)
    }

    private var size: CGSize {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.coordinateSpace.bounds.size
        return Self.size(of: picture?.size, in: window ?? CGSize(width: 390, height: 844))
    }

    var body: some View {
        let size = size
        VStack(spacing: 0) {
            Color(.secondarySystemBackground)
                .frame(width: size.width, height: size.height)
                .overlay {
                    if !item.streamOnly, let picture { Image(uiImage: picture).resizable().scaledToFill() } else { LibraryIcon(item: item, size: 88) }
                }
                .overlay { if !item.streamOnly, let clip { ClipView(url: clip) } }
                .clipped()
            if let note = item.controllerNote {
                Text(note).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
            }
        }
        .background(Color(.secondarySystemBackground))
        .task {
            guard item.listing.kind == .noodlet, !reduceMotion else { return }
            clip = try? await item.chats.library.clip(of: item.listing.id)
        }
    }
}

/// Puts the shown space's pins in order.
struct PinArranger: View {
    struct Pin: Identifiable {
        let id: CustomSpace.Member
        let title: String
        let icon: AnyView
    }

    let pins: [Pin]
    let arrange: ([CustomSpace.Member]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(pins) { pin in
                    HStack(spacing: 12) {
                        pin.icon
                        Text(pin.title).lineLimit(1)
                    }
                }
                .onMove { source, destination in
                    var order = pins.map(\.id)
                    order.move(fromOffsets: source, toOffset: destination)
                    arrange(order)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Arrange Pins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
    }
}

extension LibraryItem {
    @MainActor var sharingAction: String? {
        guard listing.kind == .noodlet else { return nil }
        return chats.library.sharingAction(for: listing.id) { id in
            guard let bot = chats.agent(id) else { return false }
            return bot.owner == nil
        }
    }

    @MainActor func sharingSheet(hubs: [HubChats], close: @escaping @MainActor () -> Void) -> some View {
        let managing = chats.library.share(of: listing.id) != nil
        let destinations = (managing || hubs.isEmpty ? [chats] : hubs).map { hub in
            NoodletDestination(hub.pairing) { try? await hub.refreshNoodlets(force: true) }
        }
        return NoodletSharing(item: listing, hubs: destinations, managing: managing) {
            guard sharingAction != nil, chats.library.share(of: listing.id) == nil else {
                throw LinkError("This noodlet is no longer available.")
            }
            return try await NoodletTransfer.from(chats.pairing, id: listing.id)
        } close: { close() }
    }
}
