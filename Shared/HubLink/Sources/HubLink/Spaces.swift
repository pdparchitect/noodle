// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The spaces available on one device. A phone has joined Hubs but no conversations of its own.
/// The host translates members to its own conversation IDs.
public struct Spaces: Sendable {
    public enum Choice: Hashable, Sendable {
        case all, here, hub(String), custom(UUID)
    }

    private let here: (stored: String, title: String, key: String?)?
    private let hubs: [(key: String?, name: String)]
    private let order: HubSpaceOrder
    private let custom: [CustomSpace]
    public let shown: Choice
    public let shownCustom: CustomSpace?

    public init(stored: String?, here: (stored: String, title: String, key: String?)? = nil,
                hubs: [(key: String?, name: String)], order: HubSpaceOrder = HubSpaceOrder(), custom: [CustomSpace]) {
        self.here = here
        self.hubs = hubs
        self.order = order
        self.custom = custom
        if let stored, !hubs.isEmpty, stored == here?.stored {
            shown = .here
        } else if let stored, hubs.contains(where: { $0.key == stored }) {
            shown = .hub(stored)
        } else if let stored, let space = custom.first(where: { $0.id.uuidString == stored }) {
            shown = .custom(space.id)
            shownCustom = space
            return
        } else {
            // A Hub may have been left, or a space deleted on another device.
            shown = .all
        }
        shownCustom = nil
    }

    public var choices: [(choice: Choice, title: String)] {
        var result: [(Choice, String)] = [(.all, "All")]
        if let here, !hubs.isEmpty { result.append((.here, here.title)) }
        let joined = hubs.compactMap { hub in hub.key.map { (key: $0, name: hub.name) } }
        result += order.sorted(joined, key: { $0.key }).map { (.hub($0.key), $0.name) }
        result += custom.map { (.custom($0.id), $0.name) }
        return result
    }

    public func stored(_ choice: Choice) -> String? {
        switch choice {
        case .all: nil
        case .here: here?.stored
        case .hub(let key): key
        case .custom(let id): id.uuidString
        }
    }

    /// The resolver receives nil for local conversations, including those added before this device had a Hub key.
    /// Unreachable members stay in the space for when their Hub is joined again.
    private func conversation<ID>(_ member: CustomSpace.Member, resolve: (String?, UUID) -> ID?) -> ID? {
        if let here, member.hub == nil || member.hub == here.key {
            return resolve(nil, member.id)
        }
        guard let hub = member.hub, hubs.contains(where: { $0.key == hub }) else { return nil }
        return resolve(hub, member.id)
    }

    /// Use the exact stored member when removing it.
    public func heldMember<ID: Equatable>(for id: ID, in space: CustomSpace,
                                          resolve: (String?, UUID) -> ID?) -> CustomSpace.Member? {
        space.members.first { conversation($0, resolve: resolve) == id }
    }

    /// Use the exact stored pin when removing or moving it.
    public func heldPin<ID: Equatable>(for id: ID, in space: CustomSpace, resolve: (String?, UUID) -> ID?) -> CustomSpace.Member? {
        space.pins.first { conversation($0, resolve: resolve) == id }
    }

    /// Nil in All. The host supplies the conversations owned by each Hub, excluding local groups it mirrors.
    public func conversationIDs<ID: Hashable>(all: @autoclosure () -> [ID], onHubs: @autoclosure () -> [ID],
                                              onHub: (String) -> [ID],
                                              resolve: (String?, UUID) -> ID?) -> Set<ID>? {
        switch shown {
        case .all: return nil
        case .here: return Set(all()).subtracting(onHubs())
        case .hub(let key): return Set(onHub(key))
        case .custom: return Set((shownCustom?.members ?? []).compactMap { conversation($0, resolve: resolve) })
        }
    }

    /// A custom space keeps its own pins. Elsewhere the host uses its device's or the selected Hub's pins.
    public func customPins<ID>(resolve: (String?, UUID) -> ID?) -> [ID]? {
        shownCustom.map { pins(in: $0, resolve: resolve) }
    }

    /// A space's pins this device can reach, in order; of All too.
    public func pins<ID>(in space: CustomSpace, resolve: (String?, UUID) -> ID?) -> [ID] {
        space.pins.compactMap { conversation($0, resolve: resolve) }
    }
}
