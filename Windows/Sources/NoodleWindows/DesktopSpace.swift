// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

/// A Hub's conversations by their persistent IDs. The sidebar uses a process-local ID based on
/// HubChats and the thread (a bot's ID differs from its conversation's). Never save that ID.
struct SpaceHub {
    let key: String
    let name: String
    let rows: [UUID: String]
    var bots: [UUID: Set<UUID>] = [:]
    var library: [LibraryListing] = []
}

extension LibraryListing {
    static func sidebarID(hub: String?, id: UUID) -> String { "library/\(hub ?? "")/\(id)" }
    var sidebarID: String { Self.sidebarID(hub: hub, id: id) }

    /// Keep the full name available when the sidebar truncates it. Announce the kind only once.
    var sidebarLabel: String {
        [title, kindName.lowercased(), detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func row(pinned: Bool) -> ChatRow {
        let line = detail.flatMap { $0.isEmpty ? nil : $0 } ?? kindName
        return ChatRow(id: sidebarID, title: title, lastActivity: .distantPast, picture: .person(title),
                isUnread: false, isWorking: false, isPinned: pinned, isArchived: false, isOwned: true,
                tip: title + "\n" + line, detail: line, listing: self)
    }
}

/// One sidebar refresh, with the same Hub identities for the list, search results, tasks and pins.
struct DesktopSpace {
    let spaces: Spaces
    let hubs: [SpaceHub]
    let ids: Set<String>?
    let pins: [String]?
    let pinSpace: CustomSpace?
    let library: [LibraryListing]
    private let libraryMembers: [String: CustomSpace.Member]

    init(stored: String?, order: HubSpaceOrder, custom: [CustomSpace], hubs: [SpaceHub], local: @autoclosure () -> [String],
         all: @autoclosure () -> CustomSpace? = nil) {
        self.hubs = hubs
        let spaces = Spaces(stored: stored, here: ("this-pc", "This PC", nil),
                             hubs: hubs.map { ($0.key, $0.name) }, order: order, custom: custom)
        self.spaces = spaces
        func rows(_ key: String) -> [String] { hubs.first { $0.key == key }.map { Array($0.rows.values) } ?? [] }
        func resolve(_ key: String?, _ conversation: UUID) -> String? {
            Self.resolve(key, conversation, hubs: hubs)
        }
        let remote = spaces.shown == .here ? hubs.flatMap { $0.rows.values } : []
        ids = spaces.conversationIDs(all: local() + remote, onHubs: remote, onHub: rows, resolve: resolve)
        pinSpace = spaces.shown == .all ? all() : spaces.shownCustom
        // A bot's UUID is only meaningful on its own Hub. Scope assignments before matching them.
        let members = spaces.shownCustom?.members ?? []
        let library = hubs.flatMap { hub in
            let bots = Set(members.filter { $0.hub == hub.key }.flatMap { hub.bots[$0.id] ?? [] })
            return spaces.library(hub.library, bots: bots)
        }
        self.library = library
        // Resolve every pin against the current space in one pass, including when reordering a long list.
        let membersByID = Dictionary(library.map { ($0.sidebarID, $0.pin) }, uniquingKeysWith: { first, _ in first })
        libraryMembers = membersByID
        pins = pinSpace.map { space in
            spaces.pins(in: space) { key, id in
                if let chat = resolve(key, id) { return chat }
                let item = LibraryListing.sidebarID(hub: key, id: id)
                return membersByID[item] == nil ? nil : item
            }
        }
    }

    private static func resolve(_ key: String?, _ conversation: UUID, hubs: [SpaceHub]) -> String? {
        guard let key else { return conversation.uuidString }
        return hubs.first { $0.key == key }?.rows[conversation]
    }

    func holdsWork(_ member: CustomSpace.Member?) -> Bool {
        guard let ids else { return true }
        guard let member, let id = Self.resolve(member.hub, member.id, hubs: hubs) else { return false }
        return ids.contains(id)
    }

    func held(_ id: String, in space: CustomSpace) -> CustomSpace.Member? {
        spaces.heldMember(for: id, in: space) { Self.resolve($0, $1, hubs: hubs) }
    }

    func member(_ id: String) -> CustomSpace.Member? {
        if id.hasPrefix("library/") { return libraryMembers[id] }
        if let uuid = UUID(uuidString: id) { return CustomSpace.Member(hub: nil, id: uuid) }
        for hub in hubs {
            if let row = hub.rows.first(where: { $0.value == id }) {
                return CustomSpace.Member(hub: hub.key, id: row.key)
            }
        }
        return nil
    }

    func row(_ row: ChatRow) -> ChatRow {
        var result = row
        if let pins, ids?.contains(row.id) != false { result.isPinned = pins.contains(row.id) }
        return result
    }
}

extension DesktopSource {
    var hidesSuspended: Bool {
        get { defaults.bool(forKey: SuspendedChats.key) }
        set {
            defaults.set(newValue, forKey: SuspendedChats.key)
            defaults.synchronize()
        }
    }

    private static let spaceKey = "Noodle.space"

    var shownSpace: DesktopSpace {
        DesktopSpace(stored: spaceList == nil ? nil : defaults.string(forKey: Self.spaceKey),
                     order: HubSpaceOrder(stored: defaults.string(forKey: HubSpaceOrder.key) ?? ""),
                     custom: spaceList?.spaces ?? [], hubs: remote.spaceHubs,
                     local: Array(local.listedChatIDs) + local.archived.map(\.id), all: spaceList?.space(CustomSpace.allID))
    }

    /// Drag and keyboard moves affect only visible pins. SpaceList keeps unavailable ones in place.
    func movePin(_ id: String, onto target: String, in choice: Spaces.Choice) async throws {
        let space = shownSpace
        guard space.spaces.shown == choice, let pinSpace = space.pinSpace, id != target,
              let moving = space.member(id), let destination = space.member(target) else { return }
        let sidebar = ChatSection.sidebar(sections(in: space), hideSuspended: hidesSuspended, searching: false)
        let shown = sidebar.visible.first { $0.title == "Pinned" }?.rows ?? []
        let visible = Set(shown.compactMap { space.member($0.id) })
        try await spaceEdits?.edit { list in
            guard var pins = list.space(pinSpace.id)?.pins.filter(visible.contains),
                  let from = pins.firstIndex(of: moving), let to = pins.firstIndex(of: destination) else { return }
            pins.insert(pins.remove(at: from), at: to)
            try list.arrangePins(pins, in: pinSpace.id)
        }
        changed?()
    }

    func choose(_ choice: Spaces.Choice) {
        defaults.set(shownSpace.spaces.stored(choice), forKey: Self.spaceKey)
        defaults.synchronize()
        showsAllTasks = false
        showsAllApprovals = false
        changed?()
    }

    func moveHub(_ key: String, by step: Int) {
        var order = HubSpaceOrder(stored: defaults.string(forKey: HubSpaceOrder.key) ?? "")
        let keys = order.sorted(remote.spaceHubs, key: { $0.key }).map(\.key)
        guard let index = keys.firstIndex(of: key), keys.indices.contains(index + step) else { return }
        order.move(keys, fromOffsets: IndexSet(integer: index), toOffset: index + (step > 0 ? 2 : -1))
        defaults.set(order.stored, forKey: HubSpaceOrder.key)
        defaults.synchronize()
        changed?()
    }
}
