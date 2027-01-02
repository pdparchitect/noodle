// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import CoreSpotlight
import HubLink
import Observation
import SwiftUI

extension ConversationEntity {
    init(_ item: HubSearchItem, picture: Data?) {
        self.init(id: item.id, name: item.name, isGroup: item.kind == .group, hubName: item.hubName, picture: picture)
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = name
        let kind = isGroup ? "Group" : "Bot"
        attributes.contentDescription = hubName.map { "\(kind), \($0)" } ?? kind
        attributes.thumbnailData = picture
        return attributes
    }
}

struct NoodletEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Noodlet")
    static let defaultQuery = NoodletQuery()
    let id: String
    let name: String
    let hubName: String
    let picture: Data?

    init(_ item: HubSearchItem, picture: Data?) {
        id = item.id
        name = item.name
        hubName = item.hubName
        self.picture = picture
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "Noodlet, \(hubName)", image: .init(systemName: "square.grid.2x2"))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = name
        attributes.contentDescription = "Noodlet, \(hubName)"
        attributes.thumbnailData = picture
        return attributes
    }
}

struct NoodletQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [NoodletEntity] {
        let all = await suggestedEntities()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [NoodletEntity] {
        await suggestedEntities().filter { $0.name.localizedStandardContains(string) }
    }

    @MainActor func suggestedEntities() async -> [NoodletEntity] {
        guard let folder = AppGroup.hubs else { return [] }
        return HubMemberships(directory: folder, deviceName: "").hubs.flatMap { pairing in
            PhoneSearch.items(pairing, library: HubLibrary(pairing: pairing), bots: [], groups: [])
                .map { NoodletEntity($0, picture: nil) }
        }
    }
}

/// Existing Open Chat shortcuts keep their optional bot parameter.
struct OpenFoundConversation: OpenIntent {
    static let title: LocalizedStringResource = "Open Chat"
    static let isDiscoverable = false
    @Parameter(title: "Agent or Group") var target: ConversationEntity

    @MainActor func perform() async throws -> some IntentResult {
        PhoneSearch.shared.opening = target.id
        return .result()
    }
}

struct OpenNoodletIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Noodlet"
    @Parameter(title: "Noodlet", requestValueDialog: "Which noodlet?") var target: NoodletEntity
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    @MainActor func perform() async throws -> some IntentResult {
        PhoneSearch.shared.opening = target.id
        return .result()
    }
}

/// The app can receive an OpenIntent before its window has finished loading the joined Hubs.
@MainActor @Observable final class PhoneSearch {
    static let key = "showInSpotlight"
    static let shared = PhoneSearch(write: writeIndex)
    var opening: String?
    var unavailable = false

    private let write: (HubSearchIndex.Changes, [HubChats]) async throws -> Void
    @ObservationIgnored private var published: HubSearchIndex?
    @ObservationIgnored private var pending: (HubSearchIndex, [HubChats])?
    @ObservationIgnored private(set) var updating: Task<Void, Never>?

    init(write: @escaping (HubSearchIndex.Changes, [HubChats]) async throws -> Void) {
        self.write = write
    }

    static func items(_ pairing: HubPairing, library: HubLibrary, bots: [LinkBot], groups: [LinkGroup]) -> [HubSearchItem] {
        let revisions = Dictionary(library.noodlets.compactMap { item in
            item.pictureRevision.map { (item.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        return HubSearchItem.items(hub: CurrentHub.space(of: pairing), hubName: pairing.hubName, bots: bots, groups: groups,
                                   library: library.listings(computers: [], browsers: []) { $0 }.filter { !library.streamsOnly($0.id) },
                                   pictureRevisions: revisions)
    }

    static func snapshot(_ chats: [HubChats], enabled: Bool) -> HubSearchIndex {
        HubSearchIndex(items: enabled ? chats.flatMap {
            items($0.pairing, library: $0.library, bots: $0.agents, groups: $0.groups)
        } : [], enabled: enabled)
    }

    /// Serialize changes, including turning off search in the middle of an update.
    func publish(_ snapshot: HubSearchIndex, chats: [HubChats]) {
        pending = (snapshot, chats)
        guard updating == nil else { return }
        updating = Task {
            defer { updating = nil }
            while let (next, hubs) = pending {
                pending = nil
                guard next != published else { continue }
                do {
                    try await write(next.changes(from: published), hubs)
                    published = next
                } catch {
                    // A partial write needs a clean start next time, even when the phone's cache hasn't changed.
                    published = nil
                    NSLog("Could not update Noodle search: %@", error.localizedDescription)
                }
            }
        }
    }

    private static func writeIndex(_ changes: HubSearchIndex.Changes, chats: [HubChats]) async throws {
        let index = CSSearchableIndex.default()
        if changes.removeAll {
            try await index.deleteAppEntities(ofType: ConversationEntity.self)
            try await index.deleteAppEntities(ofType: NoodletEntity.self)
        } else if !changes.removed.isEmpty {
            try await index.deleteAppEntities(identifiedBy: changes.removed, ofType: ConversationEntity.self)
            try await index.deleteAppEntities(identifiedBy: changes.removed, ofType: NoodletEntity.self)
        }
        let updates = Dictionary(grouping: changes.updated, by: \.hub)
        for hub in chats {
            guard let items = updates[CurrentHub.space(of: hub.pairing)] else { continue }
            let threads = Dictionary(hub.listedThreads.map { ($0.conversationID, $0) }, uniquingKeysWith: { first, _ in first })
            let entries = HubChats.library(of: [hub]).filter { $0.listing.kind == .noodlet }
            let library = Dictionary(entries.map { ($0.listing.id, $0) }, uniquingKeysWith: { first, _ in first })
            var conversations = [ConversationEntity]()
            var noodlets = [NoodletEntity]()
            for item in items {
                switch item.kind {
                case .bot, .group:
                    guard let thread = threads[item.target] else { continue }
                    let picture = thumbnail(ThreadAvatar(chats: hub, thread: thread, size: 64))
                    conversations.append(ConversationEntity(item, picture: picture))
                case .noodlet:
                    guard !hub.library.streamsOnly(item.target), let entry = library[item.target] else { continue }
                    let file = await hub.library.pictureFile(of: item.target, allowDownload: false)
                    let picture = file.flatMap { UIImage(contentsOfFile: $0.path) }?
                        .preparingThumbnail(of: CGSize(width: 128, height: 128))?.pngData()
                    noodlets.append(NoodletEntity(item, picture: picture ?? thumbnail(LibraryIcon(item: entry, size: 64))))
                }
                // Limit the pictures retained during a large first publication.
                if conversations.count == 32 {
                    try await index.indexAppEntities(conversations)
                    conversations.removeAll()
                }
                if noodlets.count == 32 {
                    try await index.indexAppEntities(noodlets)
                    noodlets.removeAll()
                }
            }
            if !conversations.isEmpty { try await index.indexAppEntities(conversations) }
            if !noodlets.isEmpty { try await index.indexAppEntities(noodlets) }
        }
    }

    private static func thumbnail(_ view: some View) -> Data? {
        let renderer = ImageRenderer(content: view.environment(\.displayScale, 2))
        renderer.scale = 2
        return renderer.uiImage?.pngData()
    }
}

/// Index the joined Hubs together, independently of the space or Library section on screen.
struct PhoneSearchSource: ViewModifier {
    let chats: [HubChats]
    let ready: Bool
    let open: (NotificationRoute) -> Void
    @AppStorage(PhoneSearch.key) private var enabled = true
    @Environment(\.scenePhase) private var phase

    private struct Watch: Equatable {
        let hubs: [ObjectIdentifier]
        let enabled: Bool
    }

    func body(content: Content) -> some View {
        let search = PhoneSearch.shared
        let watch = ready && phase == .active ? Watch(hubs: chats.map(ObjectIdentifier.init), enabled: enabled) : nil
        content
            .task(id: watch) {
                guard let watch else { return }
                let updates = Observations { @MainActor [chats] in
                    for hub in chats {
                        _ = hub.threadRevision
                        _ = hub.library.noodlets
                        _ = hub.pairing.hub
                        _ = hub.pairing.status
                    }
                }
                for await _ in updates {
                    if watch.enabled {
                        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    search.publish(PhoneSearch.snapshot(chats, enabled: watch.enabled), chats: chats)
                    if !watch.enabled { return }
                }
            }
            // Explicit actions still work with Show in Spotlight off. Once the pairings
            // are known, AgentsView waits for the selected Hub's conversations to load.
            .onChange(of: AgentOpening.shared.pending(ready: ready && phase == .active), initial: true) { _, link in
                guard let link else { return }
                AgentOpening.shared.link = nil
                guard let route = CurrentHub.route(to: link, in: chats.map(\.pairing)) else {
                    search.unavailable = true
                    return
                }
                open(route)
            }
            .onChange(of: ready && phase == .active ? search.opening : nil, initial: true) { _, target in
                guard let target else { return }
                search.opening = nil
                guard let item = PhoneSearch.snapshot(chats, enabled: enabled)[target],
                      let hub = chats.first(where: { CurrentHub.space(of: $0.pairing) == item.hub }) else {
                    search.unavailable = true
                    return
                }
                open(item.route(topic: PushTopic.topic(for: hub.pairing)))
            }
    }
}

extension HubSearchItem {
    func route(topic: String) -> NotificationRoute {
        NotificationRoute(topic: topic, conversation: target, noodlet: kind == .noodlet ? target : nil)
    }
}
