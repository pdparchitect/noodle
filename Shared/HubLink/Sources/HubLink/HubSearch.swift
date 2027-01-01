// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// The names the device can offer to system search. Keep no messages, descriptions, bot
/// instructions or files. The app renders pictures from its cache only for changed items.
public struct HubSearchItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case bot, group, noodlet }

    public let hub: String
    public let hubName: String
    public let kind: Kind
    /// A bot's conversation ID (not its agent ID), a group's ID, or a noodlet's ID.
    public let target: UUID
    public let name: String

    /// Keep the IDs Shortcuts and widgets already use for conversations.
    public var id: String {
        kind == .noodlet ? "\(hub)/noodlet/\(target.uuidString)" : "\(hub)/\(target.uuidString)"
    }

    private struct Face: Equatable, Sendable {
        let name: String
        let symbol: String?
        let colour: Int
        let image: String?

        init(_ bot: LinkBot) {
            name = bot.draft.name
            symbol = bot.draft.avatarSymbolName
            colour = bot.draft.avatarColorIndex
            image = bot.draft.avatarImageData.map { bot.draft.avatarImageDigest ?? LinkPicture.digest($0) }
        }
    }

    private var faces: [Face] = []
    private var pictureRevision: String?

    /// Pass each joined Hub once, including cached lists for unreachable Hubs. Library listings
    /// already respect the Hub's offers. A private noodlet may appear in local search.
    public static func items(hub: String, hubName: String, bots: [LinkBot], groups: [LinkGroup],
                             library: [LibraryListing], pictureRevisions: [UUID: String] = [:]) -> [Self] {
        let faces = Dictionary(bots.map { ($0.id, Face($0)) }, uniquingKeysWith: { first, _ in first })
        var items = [Self]()
        for bot in bots where bot.archivedAt == nil {
            items.append(Self(hub: hub, hubName: hubName, kind: .bot, target: bot.conversationID,
                              name: bot.draft.name, faces: [faces[bot.id]].compactMap { $0 }))
        }
        for group in groups where group.archivedAt == nil {
            items.append(Self(hub: hub, hubName: hubName, kind: .group, target: group.id,
                              name: group.draft.name, faces: group.draft.botIDs.compactMap { faces[$0] }))
        }
        for item in library where item.kind == .noodlet && item.hub == hub {
            items.append(Self(hub: hub, hubName: hubName, kind: .noodlet, target: item.id,
                              name: item.title, pictureRevision: pictureRevisions[item.id]))
        }
        return items
    }
}

public struct HubSearchIndex: Equatable, Sendable {
    private let enabled: Bool
    private let byID: [String: HubSearchItem]

    public init(items: [HubSearchItem], enabled: Bool) {
        self.enabled = enabled
        byID = enabled ? Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }) : [:]
    }

    /// Resolve a tap against the current cache, even after a cold start. A missing result
    /// is gone. Never parse the identifier: the Base64 Hub key can itself contain slashes.
    public subscript(_ id: String) -> HubSearchItem? { byID[id] }

    public struct Changes: Sendable {
        public let removeAll: Bool
        public let removed: [String]
        public let updated: [HubSearchItem]
    }

    /// With no record of the last successful publication, clear the app's search domain
    /// first so a deleted conversation cannot survive a relaunch. Switch-off always clears it.
    public func changes(from previous: Self?) -> Changes {
        let reset = !enabled || previous == nil
        let old = previous?.byID ?? [:]
        return Changes(removeAll: reset,
                       removed: reset ? [] : old.keys.filter { byID[$0] == nil }.sorted(),
                       updated: byID.values.filter { old[$0.id] != $0 }.sorted { $0.id < $1.id })
    }
}
