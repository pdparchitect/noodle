// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CryptoKit
import Foundation
import HubLink

/// A copy of the inputs used by one refresh. Messages stay in HubChats.
struct WidgetHubSnapshot: Sendable {
    let key: String
    let name: String
    let folder: URL
    let agents: [LinkBot]
    let groups: [LinkGroup]
    let connected: Bool
    let library: HubLibrary
    let listings: HubLibrary.NoodletListings?
    let kept: [LinkKeptNoodlet]
    let computers: [LinkComputer]
    let browsers: [LinkBrowser]
    var latest: [UUID: Date] = [:]
    var unread: Set<UUID> = []

    @MainActor init(_ hub: HubChats) async {
        key = CurrentHub.space(of: hub.pairing)
        name = hub.pairing.hubName
        folder = hub.pairing.directory
        agents = hub.agents
        groups = hub.groups
        connected = hub.isConnected
        library = hub.library
        listings = library.noodletListings
        kept = library.noodlets
        computers = hub.computers
        browsers = hub.browsers
        for (index, bot) in agents.enumerated() {
            if index.isMultiple(of: 32) {
                if Task.isCancelled { return }
                await Task.yield()
            }
            guard bot.archivedAt == nil else { continue }
            latest[bot.conversationID] = hub.latestMessage(of: bot)?.createdAt
            if connected && hub.isUnread(bot) { unread.insert(bot.conversationID) }
        }
        if hub.storedAllPins == nil {
            for (index, group) in groups.enumerated() where group.archivedAt == nil {
                if index.isMultiple(of: 32) {
                    if Task.isCancelled { return }
                    await Task.yield()
                }
                latest[group.id] = hub.latestMessage(of: group)?.createdAt
            }
        }
    }
}

/// Serializes digest reuse. No additional manifest or picture is read from disk.
actor WidgetSource {
    typealias Source = BotWidgetPublisher.Source
    private struct Digest {
        let manifest: Data
        let revision: String?
        let value: String
    }
    private var digests: [CustomSpace.Member: Digest] = [:]
    private(set) var hashes = 0

    private struct Row {
        let member: CustomSpace.Member
        let bot: Source.Bot
        let date: Date
    }

    func build(_ snapshots: [WidgetHubSnapshot], spaces: [CustomSpace], allPins: [CustomSpace.Member]?,
               order: String) -> Source {
        let hubs = HubSpaceOrder(stored: order).sorted(snapshots, key: \.key)
        let keys = hubs.map { (key: Optional($0.key), name: $0.name) }
        var source = Source()
        var rows: [Row] = []
        var pinned: [String: [CustomSpace.Member]] = [:]
        var library: [(WidgetHubSnapshot, LibraryListing, LinkKeptNoodlet)] = []
        for hub in hubs {
            guard !Task.isCancelled else { return Source() }
            let key = hub.key
            source.folders[key] = hub.folder.lastPathComponent
            let dates = HubChats.pinDates(agents: hub.agents, groups: hub.groups, computers: hub.computers,
                                          browsers: hub.browsers, noodlets: hub.kept)
            pinned[key] = HubChats.pinOrder(dates).map { CustomSpace.Member(hub: key, id: $0) }
            for bot in hub.agents where bot.archivedAt == nil {
                let id = bot.conversationID
                rows.append(Row(member: .init(hub: key, id: id),
                                bot: .init(hub: key, hubName: hub.name, conversationID: id, face: BotFace(bot), canCall: bot.canCall),
                                date: hub.latest[id] ?? bot.createdAt))
            }
            if hub.connected {
                source.connected[key] = hub.agents.compactMap {
                    LinkWidgetBot(bot: $0, latest: hub.latest[$0.conversationID], unread: hub.unread.contains($0.conversationID))
                }
            }
            guard let listings = hub.listings else { continue }
            let kept = Dictionary(hub.kept.map { ($0.id, $0) }) { first, _ in first }
            for listing in listings.listings(on: key, bots: { $0 }) {
                guard let item = kept[listing.id], item.streamOnly != true else { continue }
                library.append((hub, listing, item))
            }
        }
        library.sort { LibraryItem.ordered($0.1, $1.1) }
        let all = allPins ?? snapshots.flatMap { hub in
            HubChats.legacyPins(in: hub.folder, threads: hub.agents.map(HubThread.bot) + hub.groups.map(HubThread.group),
                                latest: { hub.latest[$0.conversationID] ?? $0.createdAt },
                                member: { CustomSpace.Member(hub: hub.key, id: $0.conversationID) })
        }
        var membership: [CustomSpace.Member: [String]] = [:]
        let ids = [WidgetSpace.allID] + hubs.map(\.key) + spaces.map { $0.id.uuidString }
        for id in ids {
            guard !Task.isCancelled else { return Source() }
            let shown = Spaces(stored: id, hubs: keys, custom: spaces)
            let members = shown.phoneMembers
            let pins = shown.phonePins ?? pinned[id] ?? all
            source.pins[id] = pins.compactMap { pin in pin.hub.map { WidgetBot.id(hub: $0, conversationID: pin.id) } }
            let selected = rows.filter { row in
                if case .hub(let key) = shown.shown { return row.member.hub == key }
                return members?.contains(row.member) != false
            }
            let bots = HubChats.inOrder(selected, pins: pins, member: \.member, latest: \.date).map(\.bot)
            if id == WidgetSpace.allID { source.bots = bots }
            else {
                let name = shown.shownCustom?.name ?? hubs.first { $0.key == id }?.name ?? ""
                source.spaces.append(WidgetSpace(id: id, name: name, bots: bots.map(\.id)))
            }
            // A custom space can contain conversations from multiple Hubs. Bot IDs are local to a Hub.
            for hub in hubs {
                var ids = Set(selected.lazy.filter { $0.member.hub == hub.key }.map { $0.bot.face.id })
                if let members {
                    for group in hub.groups where group.archivedAt == nil && members.contains(.init(hub: hub.key, id: group.id)) {
                        ids.formUnion(group.draft.botIDs)
                    }
                }
                let items = library.compactMap { $0.1.hub == hub.key ? $0.1 : nil }
                for item in shown.library(items, bots: ids) { membership[item.pin, default: []].append(id) }
            }
        }
        var next: [CustomSpace.Member: Digest] = [:]
        for (hub, listing, kept) in library {
            guard !Task.isCancelled else { return Source() }
            let pin = listing.pin
            let art: String
            if let cached = digests[pin], cached.manifest == kept.manifest, cached.revision == kept.pictureRevision {
                art = cached.value
            } else {
                let key = hub.key + listing.id.uuidString + (kept.pictureRevision ?? "")
                let digest = SHA256.hash(data: kept.manifest + Data(key.utf8))
                art = digest.map { String(format: "%02x", $0) }.joined()
                hashes += 1
            }
            next[pin] = Digest(manifest: kept.manifest, revision: kept.pictureRevision, value: art)
            let item = WidgetNoodlet(hub: hub.key, uuid: listing.id, title: listing.title, category: listing.category,
                                     isPrivate: listing.isPrivate, spaces: membership[pin] ?? [], artwork: art)
            let folder = hub.folder.lastPathComponent
            source.artwork.append(.init(item: item, library: hub.library, manifest: kept.manifest,
                                        cache: DownloadedNoodlet.root.appendingPathComponent(folder, isDirectory: true),
                                        pictureRevision: kept.pictureRevision, previewFolder: folder))
        }
        digests = next
        return source
    }
}

extension BotWidgetPublisher {
    static func source(chats: [HubChats], spaces: [CustomSpace], order: String = "", builder: WidgetSource = WidgetSource()) async -> Source {
        var snapshots: [WidgetHubSnapshot] = []
        for hub in chats {
            guard !Task.isCancelled else { return Source() }
            snapshots.append(await WidgetHubSnapshot(hub))
        }
        return await builder.build(snapshots, spaces: spaces, allPins: chats.first?.storedAllPins, order: order)
    }
}
