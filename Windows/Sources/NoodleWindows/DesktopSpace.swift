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
}

/// One sidebar refresh, with the same Hub identities for the list, search results, tasks and pins.
struct DesktopSpace {
    let spaces: Spaces
    let hubs: [SpaceHub]
    let ids: Set<String>?
    let pins: [String]?

    init(stored: String?, order: HubSpaceOrder, custom: [CustomSpace], hubs: [SpaceHub], local: @autoclosure () -> [String]) {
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
        pins = spaces.customPins(resolve: resolve)
    }

    private static func resolve(_ key: String?, _ conversation: UUID, hubs: [SpaceHub]) -> String? {
        guard let key else { return conversation.uuidString }
        return hubs.first { $0.key == key }?.rows[conversation]
    }

    func holdsWork(_ member: CustomSpace.Member?) -> Bool {
        guard let ids else { return true }
        guard let member, let id = Self.resolve(member.hub, member.conversation, hubs: hubs) else { return false }
        return ids.contains(id)
    }

    func held(_ id: String, in space: CustomSpace) -> CustomSpace.Member? {
        spaces.heldMember(for: id, in: space) { Self.resolve($0, $1, hubs: hubs) }
    }

    func member(_ id: String) -> CustomSpace.Member? {
        if let uuid = UUID(uuidString: id) { return CustomSpace.Member(hub: nil, conversation: uuid) }
        for hub in hubs {
            if let row = hub.rows.first(where: { $0.value == id }) {
                return CustomSpace.Member(hub: hub.key, conversation: row.key)
            }
        }
        return nil
    }

    func row(_ row: ChatRow) -> ChatRow {
        var result = row
        if let pins, ids?.contains(row.id) == true { result.isPinned = pins.contains(row.id) }
        return result
    }
}

extension DesktopSource {
    private static let spaceKey = "Noodle.space"

    var shownSpace: DesktopSpace {
        DesktopSpace(stored: spaceList == nil ? nil : defaults.string(forKey: Self.spaceKey),
                     order: HubSpaceOrder(stored: defaults.string(forKey: HubSpaceOrder.key) ?? ""),
                     custom: spaceList?.spaces ?? [], hubs: remote.spaceHubs,
                     local: Array(local.listedChatIDs) + local.archived.map(\.id))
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
