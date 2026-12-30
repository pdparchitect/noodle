// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import HubLink
import NoodleCore
import NoodleRuntime
import NoodleRuntimeSettings

struct SidebarView: View {
    var focusComposer: () -> Void = {}
    var focusRequest: UUID? = nil
    @Environment(NoodleStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchIsFocused: Bool
    @State private var kickRequest: AgentKickRequest?
    @State private var newSessionAgent: AgentRecord?

    var body: some View {
        @Bindable var store = store

        // The rows are read in a view of their own: this one carries the search field, a toolbar item
        // that AppKit lays out again whenever this body runs.
        SidebarList(kickRequest: $kickRequest, newSessionAgent: $newSessionAgent, searchIsFocused: searchIsFocused,
            focusComposer: focusComposer, focusRequest: focusRequest)
        // An empty space's list takes a sliver of the column; framed, its tint and empty state span the column
        // rather than standing in the middle as a dark stripe.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(SidebarToolDialogs(controller: store.connectionsController))
        .modifier(AgentKickConfirmation(store: store, request: $kickRequest))
        .modifier(NewSessionConfirmation(store: store, agent: $newSessionAgent))
        .scrollContentBackground(.hidden)
        .background(Color.black.opacity(colorScheme == .dark ? 0.24 : 0.04).ignoresSafeArea())
        .searchable(text: $store.searchText, placement: .sidebar, prompt: "Search")
        .controlSize(.large)
        .searchFocused($searchIsFocused)
        .overlay { SidebarEmptyState() }
        .onAppear {
            store.markSelectedConversationReadIfVisible()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.markSelectedConversationReadIfVisible()
            store.fetchSpaces()
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
            searchIsFocused = true
        }
    }

}

private struct SidebarEmptyState: View {
    @Environment(NoodleStore.self) private var store

    var body: some View {
        if let search = store.sidebarSearch {
            if search.isEmpty { ContentUnavailableView.search(text: store.searchText) }
        } else if !store.conversations.isEmpty && store.filteredConversations.isEmpty {
            // A space with nothing in it yet.
            ContentUnavailableView("No Bots", systemImage: "square.stack")
                // Calls held in other spaces may be listed under it.
                .allowsHitTesting(false)
        }
    }
}

/// What the sidebar's list has selected.
enum SidebarSelection: Hashable { case conversation(UUID), library(LibrarySection), pin(CustomSpace.Member) }

private struct SidebarList: View {
    @Environment(NoodleStore.self) private var store
    private func showTool(_ connection: ToolConnection) {
        store.connectionsController.showPage(connection) { [store] agent, label in
            AnyView(AgentProfileButton(agent: agent, label: label).environment(store))
        }
    }

    @AppStorage(ConversationOrder.key) private var conversationOrder = ConversationOrder.standard.rawValue
    @AppStorage(ConversationRowDetail.key) private var rowDetail = ConversationRowDetail.standard.rawValue
    @AppStorage(ConversationListStyle.key) private var style = ConversationListStyle.standard.rawValue
    @AppStorage(TaskListFilter.key) private var taskFilter = TaskListFilter.standard
    @AppStorage(SidebarTools.key) private var showsTools = false
    @AppStorage(SidebarLibrary.key) private var showsLibrary = false
    @Binding var kickRequest: AgentKickRequest?
    @Binding var newSessionAgent: AgentRecord?
    /// The pinned noodlet, computer or browser the arrow keys reached, which Return opens; a click opens it at once.
    @State private var reachedPin: CustomSpace.Member?
    let searchIsFocused: Bool
    let focusComposer: () -> Void
    let focusRequest: UUID?
    var body: some View {
        @Bindable var store = store

        let showsIcons = ConversationListStyle(rawValue: style) == .icons
        let sections = store.sidebarSections(ConversationOrder(rawValue: conversationOrder) ?? .standard)
        Group {
            if let search = store.sidebarSearch {
                searchResults(search)
            } else if showsIcons {
                // Not a list: in a list a whole grid is one row, which gives every picture the first one's menu.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        approvals(inList: false)
                        SidebarTasks(store: store, filter: taskFilter, inList: false)
                        pinnedGrid(sections.pinned)
                        grid("Unread", sections.unread)
                        grid("Bots", sections.bots)
                        grid("Groups", sections.groups)
                        if showsLibrary { SidebarLibrary(inList: false) }
                        if showsTools { SidebarTools(controller: store.connectionsController, inList: false, open: showTool) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            } else {
                List(selection: Binding(get: { selection }, set: select)) {
                    approvals(inList: true)
                    SidebarTasks(store: store, filter: taskFilter, inList: true)
                    pinnedSection(sections.pinned)
                    section("Unread", sections.unread)
                    section("Bots", sections.bots)
                    section("Groups", sections.groups)
                    if showsLibrary { SidebarLibrary(inList: true) }
                    if showsTools { SidebarTools(controller: store.connectionsController, inList: true, open: showTool) }
                }
                .listStyle(.sidebar)
                .onKeyPress(.return) {
                    guard let reachedPin else { return .ignored }
                    openPin(reachedPin)
                    return .handled
                }
            }
        }
        .modifier(ConversationListKeyboardNavigation(
            hasSelection: store.selectedConversationID != nil,
            selection: selection,
            searchIsFocused: searchIsFocused,
            focusComposer: focusComposer,
            focusRequest: focusRequest
        ))
        .onChange(of: store.selectedConversationID) { _, conversationID in
            store.markConversationRead(conversationID)
            reachedPin = nil
        }
        .modifier(LibraryUpdater(shown: showsLibrary, pinned: store.pinsMayHoldNoodlets))
    }

    private var selection: SidebarSelection? {
        reachedPin.map(SidebarSelection.pin) ?? store.libraryShown.map(SidebarSelection.library) ?? store.selectedConversationID.map(SidebarSelection.conversation)
    }

    private func select(_ row: SidebarSelection?) {
        reachedPin = nil
        switch row {
        case .pin(let pin):
            reachedPin = pin
            guard NSApp.currentEventIsClick else { return }
            openPin(pin)
            // Let go of again, so the conversation shown keeps the highlight and the next click opens it too.
            DispatchQueue.main.async { reachedPin = nil }
        case .library(let section): store.showLibrary(section)
        case .conversation(let id): select(id)
        case nil: select(UUID?.none)
        }
    }

    private func openPin(_ pin: CustomSpace.Member) {
        if case .library(let item) = store.pinned.first(where: { $0.id == pin })?.content { store.openListing(item) }
    }

    private func approvals(inList: Bool) -> some View {
        SidebarApprovals(store: store, agents: store.agents, inList: inList,
                         holds: { store.spaceHoldsCall($0, of: $1) }, showAllSpaces: { store.showSpace(nil) })
    }

    /// A conversation clicked starts in its input; one reached with the arrow keys leaves the list focused.
    /// Asked here, since the views showing it learn of the selection only after the click.
    private func select(_ id: UUID?) {
        let clicked = NSApp.currentEventIsClick
        if id != store.selectedConversationID { store.selectedConversationID = id }
        if clicked, id != nil { DispatchQueue.main.async(execute: focusComposer) }
    }

    /// One list, whichever style the sidebar has: the bots and groups that match, then each message that does.
    private func searchResults(_ search: NoodleStore.SidebarSearch) -> some View {
        SidebarSearchResults(
            sections: [("Bots", search.bots), ("Groups", search.groups)],
            others: search.library.map { section in
                (section.title, section.items.map { ("\($0.hub ?? ""):\($0.id)", AnyView(LibrarySearchRow(item: $0))) })
            },
            mentions: search.mentions, hiddenMentions: search.hiddenMentions, term: ConversationSearch(store.searchText),
            selection: store.selectedConversationID, select: select,
            pickMessage: { match in
                select(match.conversationID)
                store.revealMessage(match.messageID, in: match.conversationID)
            },
            showAll: { store.showsAllMentions = true },
            conversation: { id in store.conversations.first { $0.id == id } },
            mentionPicture: { AnyView(ConversationAvatar(participants: store.shownParticipants(for: $0), isGroup: $0.kind == .group, size: 42)) },
            mentionTitle: { store.title(for: $0) },
            row: { conversationRow($0) },
            menu: { menu(for: $0) })
    }

    @ViewBuilder
    private func pinnedSection(_ pinned: [NoodleStore.Pinned]) -> some View {
        if !pinned.isEmpty {
            Section("Pinned") {
                ForEach(pinned) { pin in
                    switch pin.content {
                    case .conversation(let conversation):
                        conversationRow(conversation)
                            .tag(SidebarSelection.conversation(conversation.id))
                            .contextMenu { menu(for: conversation) }
                    case .library(let item):
                        LibraryPin(item: item).tag(SidebarSelection.pin(item.pin)).contextMenu { LibraryMenu(item: item) }
                    }
                }
                .onMove(perform: store.movePins)
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ conversations: [BotConversation]) -> some View {
        if !conversations.isEmpty {
            Section(title) {
                ForEach(conversations) { conversation in
                    conversationRow(conversation)
                        .tag(SidebarSelection.conversation(conversation.id))
                        .contextMenu { menu(for: conversation) }
                }
            }
        }
    }

    private func conversationRow(_ conversation: BotConversation) -> some View {
        ConversationRow(conversationID: conversation.id, isGroup: conversation.kind == .group,
            isSelected: store.selectedConversationID == conversation.id,
            content: ConversationRowContent(conversation, store: store, detail: ConversationRowDetail(rawValue: rowDetail) ?? .standard))
            .equatable()
            // Outside the equatable row, where the list can see them.
            .sidebarItemInsets()
    }

    /// A section as a grid of pictures under its title, set like a list's section header.
    @ViewBuilder
    private func grid(_ title: String, _ conversations: [BotConversation]) -> some View {
        if !conversations.isEmpty {
            SidebarGridHeading(title: title)
            ConversationIconGrid { ForEach(conversations) { conversationIcon($0) } }
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func pinnedGrid(_ pinned: [NoodleStore.Pinned]) -> some View {
        if !pinned.isEmpty {
            SidebarGridHeading(title: "Pinned")
            ArrangeableIconGrid(items: pinned, arrange: store.arrangePins) { pin in
                switch pin.content {
                case .conversation(let conversation): conversationIcon(conversation)
                case .library(let item):
                    LibraryPin(item: item, isTile: true)
                        .onTapGesture { store.openListing(item) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { store.openListing(item) }
                        .contextMenu { LibraryMenu(item: item) }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func conversationIcon(_ conversation: BotConversation) -> some View {
        ConversationIcon(conversationID: conversation.id, isGroup: conversation.kind == .group,
            isSelected: store.selectedConversationID == conversation.id,
            content: ConversationRowContent(conversation, store: store, detail: ConversationRowDetail(rawValue: rowDetail) ?? .standard))
            .equatable()
            // Like a row clicked: selected, and its input focused.
            .onTapGesture {
                store.selectedConversationID = conversation.id
                DispatchQueue.main.async(execute: focusComposer)
            }
            .contextMenu { menu(for: conversation) }
    }

    @ViewBuilder
    private func menu(for conversation: BotConversation) -> some View {
        // How a window is opened decides its mode, so this also docks a floating one.
        Button("Open in New Window") { store.dockConversation(conversation.id) }
        Button("Float on Top") { store.floatConversation(conversation.id) }
        Divider()
        if store.isPinned(conversation.id) {
            Button("Unpin") { store.setPinned(false, conversationID: conversation.id) }
        } else {
            Button("Pin") { store.setPinned(true, conversationID: conversation.id) }
        }
        if store.canNotifyMentions(conversation) {
            NotificationsPicker(chosen: Binding(
                get: { store.chosenNotifications(of: conversation.id) ?? .default },
                set: { store.setNotifications($0, conversationID: conversation.id) }),
                defaultIsMentions: store.defaultNotifications(of: conversation.id) == .mentions)
        } else if store.canMute(conversation) {
            if store.isMuted(conversation.id) {
                Button("Unmute") { store.setMuted(false, conversationID: conversation.id) }
            } else {
                Button("Mute") { store.setMuted(true, conversationID: conversation.id) }
            }
        }
        ShareWithDevicesToggle(thisMac: store.thisMac, conversation: conversation, conversations: store.conversations)
        Menu("Spaces") {
            ForEach(store.customSpaces) { space in
                Toggle(space.name, isOn: Binding(get: { store.isMember(conversation.id, of: space.id) },
                                                 set: { store.setMember($0, of: space.id, conversationID: conversation.id) }))
            }
            if !store.customSpaces.isEmpty { Divider() }
            Button("New Space…") { store.spaceNaming = .init(adding: conversation.id) }
        }
        Divider()
        switch conversation.kind {
        case .group:
            Button("Edit Group…") { store.groupBeingEdited = conversation }
            Button("Change Background…") { store.backgroundBeingEdited = conversation }
        case .direct:
            if let agent = store.participants(for: conversation).first, !store.isShared(agent.id) {
                Button("Edit Bot…") {
                    store.agentBeingEdited = agent
                }
            }
            Button("Change Background…") { store.backgroundBeingEdited = conversation }
            if let agent = store.participants(for: conversation).first, store.runsHere(agent.id) {
                Divider()
                AgentHousekeepingItems(agent: agent, runtime: store.runtime, repository: store.repository,
                    showActivity: { store.showActivity(for: agent) }, filterUsage: { store.usage.agentFilter = agent.id },
                    revealWorkspace: { store.revealWorkspace(for: agent) }, kick: { kickRequest = $0 },
                    newSession: { newSessionAgent = agent })
            } else if let agent = store.participants(for: conversation).first, store.canShowActivity(agent.id) {
                Divider()
                Button("Show Activity") { store.showActivity(for: agent) }
            }
        }
        switch conversation.kind {
        case .group:
            Divider()
            if store.canSuspendBots(in: conversation) { SuspendGroupBotsMenu(conversation: conversation) }
            Button("Archive Group") { store.setArchived(true, conversationID: conversation.id) }
        case .direct:
            if let agent = store.participants(for: conversation).first, !store.isShared(agent.id) {
                Divider()
                if store.canStop(agent.id) { Button("Stop") { store.stop(agentID: agent.id) } }
                if store.canSuspend(agent.id) { SuspendBotMenu(agent: agent) }
                Button("Archive Bot") { store.setArchived(true, agentID: agent.id) }
            }
        }
    }
}

/// A grid of pictures, where one dragged onto another's place takes it while the others make room, and the
/// new order is handed over once it is let go.
struct ArrangeableIconGrid<Item: Identifiable, Icon: View>: View where Item.ID: Sendable {
    let items: [Item]
    let arrange: ([Item.ID]) -> Void
    @ViewBuilder let icon: (Item) -> Icon
    @State private var frames: [Item.ID: CGRect] = [:]
    /// The picture in hand, where in it the pointer took hold, where the pointer is, and the order so far.
    @State private var dragged: (id: Item.ID, grip: CGPoint, pointer: CGPoint, order: [Item.ID])?

    private static var space: String { "icons" }

    var body: some View {
        ConversationIconGrid {
            ForEach(shown) { item in
                icon(item)
                    .offset(offset(of: item.id))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[item.id] = $0 }
                    // The one in hand stays under the pointer while the others make room.
                    .transaction { if dragged?.id == item.id { $0.animation = nil } }
                    .zIndex(dragged?.id == item.id ? 1 : 0)
                    // A press that moves is a drag, not a click.
                    .highPriorityGesture(drag(item.id), including: .all)
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    /// One pinned or unpinned during the drag shows last or goes.
    private var shown: [Item] {
        guard let order = dragged?.order else { return items }
        return order.compactMap { id in items.first { $0.id == id } } + items.filter { !order.contains($0.id) }
    }

    private func offset(of id: Item.ID) -> CGSize {
        guard let dragged, dragged.id == id, let frame = frames[id] else { return .zero }
        return CGSize(width: dragged.pointer.x - dragged.grip.x - frame.minX, height: dragged.pointer.y - dragged.grip.y - frame.minY)
    }

    private func drag(_ id: Item.ID) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
            .onChanged { value in
                guard let frame = frames[id] else { return }
                var next = dragged ?? (id, CGPoint(x: value.startLocation.x - frame.minX, y: value.startLocation.y - frame.minY),
                                       value.location, items.map(\.id))
                next.pointer = value.location
                dragged = next
                guard let from = next.order.firstIndex(of: id),
                      let to = next.order.firstIndex(where: { $0 != id && frames[$0]?.contains(value.location) == true }) else { return }
                next.order.insert(next.order.remove(at: from), at: to)
                withAnimation(.snappy) { dragged = next }
            }
            .onEnded { _ in
                let order = dragged?.order
                withAnimation(.snappy) {
                    if let order { arrange(order) }
                    dragged = nil
                }
            }
    }
}

/// What a sidebar row shows. The list works it out, so a message or a status change redraws only the rows it changes.
struct ConversationRowContent: Equatable {
    var participants: [AgentRecord]
    var title: String
    var timestamp: String
    var pause: String?
    var pauseTone = PauseTone.attention
    var detail: String
    var runtimeStatus: ConversationRuntimeStatus
    var runtimeHelp: String
    var isUnread: Bool
    var isMuted: Bool

    @MainActor init(_ conversation: BotConversation, store: NoodleStore, detail: ConversationRowDetail) {
        participants = store.shownParticipants(for: conversation)
        title = store.title(for: conversation)
        timestamp = SidebarTimestamp.text(for: store.lastMessageDate(of: conversation))
        let shownPause = store.sidebarPause(for: conversation)
        pause = shownPause?.summary
        pauseTone = shownPause?.tone ?? .attention
        self.detail = store.sidebarDetail(for: conversation, showing: detail)
        runtimeStatus = store.runtimeStatus(for: conversation)
        runtimeHelp = store.runtimeHelp(for: conversation)
        isUnread = store.hasUnreadMessages(in: conversation)
        isMuted = store.isMuted(conversation.id)
    }
}

private struct ConversationRow: View, Equatable {
    @Environment(NoodleStore.self) private var store
    let conversationID: UUID
    let isGroup: Bool
    /// Not drawn by the row, but the list's selection look reaches it only when the row is updated.
    let isSelected: Bool
    let content: ConversationRowContent

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.conversationID == b.conversationID && a.isGroup == b.isGroup && a.isSelected == b.isSelected && a.content == b.content
    }

    var body: some View {
        SidebarItemRow(title: content.title, detail: detail, timestamp: timestamp, pause: pause, pauseTone: content.pauseTone) { size in
            ZStack(alignment: .bottomTrailing) {
                ConversationAvatar(
                    participants: content.participants,
                    isGroup: isGroup,
                    size: size
                )
                .runtimeLook(content.runtimeStatus, size: size)
                if content.runtimeStatus.hasMark {
                    RuntimeStatusMark(status: content.runtimeStatus, size: 10)
                        .padding(2)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .padding(-2)
                }
            }
            .help(runtimeHelp)
        }
        .conversationDropTarget { store.drop($0, onConversation: conversationID) }
        .overlay(alignment: .leading) {
            if content.isUnread {
                // Kept in the leading inset, 5 points before the avatar.
                UnreadDot(isMuted: content.isMuted).offset(x: -13)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(runtimeHelp)
    }

    private var timestamp: String { content.timestamp }
    private var runtimeHelp: String { content.runtimeHelp }
    private var pause: String? { content.pause }
    private var detail: String { content.detail }

    private var accessibilityLabel: String {
        let unread = content.isUnread ? "Unread, " : ""
        let muted = content.isMuted ? "Muted, " : ""
        let paused = pause.map { "\($0), " } ?? ""
        return "\(unread)\(muted)\(content.title), \(paused)\(detail)"
    }
}

/// A bot or group in the sidebar's icon view: its picture, name and a short line on what it is doing.
private struct ConversationIcon: View, Equatable {
    @Environment(NoodleStore.self) private var store
    @State private var isDropTargeted = false
    let conversationID: UUID
    let isGroup: Bool
    let isSelected: Bool
    let content: ConversationRowContent

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.conversationID == b.conversationID && a.isGroup == b.isGroup && a.isSelected == b.isSelected && a.content == b.content
    }

    var body: some View {
        let label = SidebarIconLabel(pause: content.pause, tone: content.pauseTone, status: content.runtimeStatus, detail: content.detail)
        SidebarItemTile(title: content.title, detail: label.text, tone: label.tone.style,
                        emphasized: label.tone != .detail, selected: isSelected, targeted: isDropTargeted) { size in
            ZStack(alignment: .bottomTrailing) {
                ConversationAvatar(participants: content.participants, isGroup: isGroup, size: size)
                    .runtimeLook(content.runtimeStatus, size: size)
                if content.runtimeStatus.hasMark {
                    RuntimeStatusMark(status: content.runtimeStatus, size: 12)
                        .padding(2)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .padding(-2)
                }
            }
            .overlay(alignment: .topLeading) {
                if content.isUnread {
                    UnreadDot(isMuted: content.isMuted, size: 10, ringed: true).offset(x: -2, y: -2)
                }
            }
            .help(content.runtimeHelp)
        }
        // A file dropped here goes to this conversation, as on a row.
        .onDrop(of: AttachmentTransfer.dropContentTypes, isTargeted: $isDropTargeted) { providers in
            store.drop(providers, onConversation: conversationID)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(label))
        .accessibilityValue(content.runtimeHelp)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func accessibilityLabel(_ label: SidebarIconLabel) -> String {
        let unread = content.isUnread ? "Unread, " : ""
        let muted = content.isMuted ? "Muted, " : ""
        return "\(unread)\(muted)\(content.title), \(label.text)"
    }
}

/// The short line under a picture in the icon view: why its bot waits, that it is working, or else the row's line.
struct SidebarIconLabel: Equatable {
    enum Tone {
        case attention, working, detail

        var style: AnyShapeStyle {
            switch self {
            case .attention: AnyShapeStyle(.orange)
            case .working: AnyShapeStyle(Color.accentColor)
            case .detail: AnyShapeStyle(.secondary)
            }
        }
    }

    var text: String
    var tone: Tone

    init(text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }

    /// A suspended bot's tile reads as its detail: suspending was deliberate.
    init(pause: String?, tone pauseTone: PauseTone = .attention, status: ConversationRuntimeStatus, detail: String) {
        if let pause { self.init(text: pause, tone: pauseTone == .suspended ? .detail : .attention) }
        else if status == .working { self.init(text: "Working", tone: .working) }
        else { self.init(text: detail, tone: .detail) }
    }
}



/// View › Sidebar › Space Picker: the shown space in the sidebar's toolbar, beside the window's buttons, to
/// switch without the Spaces menu. The toolbar shows it only while there is more than one space.
struct SidebarSpacePicker: View {
    static let key = "sidebarSpacePicker"
    @Environment(NoodleStore.self) private var store

    var body: some View {
        let choices = store.spaceChoices
        Menu {
            SpaceChoiceItems(store: store, choices: choices)
            Divider()
            SpaceEditingItems(store: store)
        } label: {
            HStack(spacing: 4) {
                Text(choices.first { $0.choice == store.shownSpace }?.title ?? "All")
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Space")
    }
}
