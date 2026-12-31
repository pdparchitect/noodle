// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import AppKit
import CoreSpotlight
import NoodleCore
import NoodleRuntimeSettings
import SwiftUI

/// Keeps the bots and groups Spotlight finds current: their names, descriptions and pictures, never what was said.
@MainActor final class SpotlightPublisher {
    /// The system's index, which holds only what this app put there.
    struct Index {
        var add: ([NoodleConversationEntity]) async throws -> Void = { try await CSSearchableIndex.default().indexAppEntities($0) }
        var remove: ([String]) async throws -> Void = {
            try await CSSearchableIndex.default().deleteAppEntities(identifiedBy: $0, ofType: NoodleConversationEntity.self)
        }
        var removeAll: () async throws -> Void = {
            try await CSSearchableIndex.default().deleteAppEntities(ofType: NoodleConversationEntity.self)
        }
    }

    private let index: Index
    private let now: () -> ContinuousClock.Instant
    private var retryAfter: ContinuousClock.Instant?
    private var published: [UUID: SpotlightEntry]?
    private var requested: [UUID: SpotlightEntry] = [:]
    private(set) var updating: Task<Void, Never>?

    init(index: Index = Index(), now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.index = index
        self.now = now
    }

    func publish(_ entries: [SpotlightEntry]) {
        requested = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard updating == nil, requested != published else { return }
        if let retryAfter, now() < retryAfter { return }
        retryAfter = nil
        updating = Task {
            defer { updating = nil }
            // Keep only the latest snapshot if a change arrives while Spotlight is working.
            while requested != published {
                let entries = requested
                let changed = entries.values.filter { published?[$0.id] != $0 }.map(\.entity)
                let gone = (published ?? [:]).keys.filter { entries[$0] == nil }.map(\.uuidString)
                do {
                    if published == nil { try await index.removeAll() }
                    if !gone.isEmpty { try await index.remove(gone) }
                    if !changed.isEmpty { try await index.add(changed) }
                    published = entries
                } catch {
                    // A partial write leaves the index unknown. The store calls publish every second.
                    published = nil
                    retryAfter = now() + .seconds(30)
                    NSLog("Noodle could not update Spotlight: %@", error.localizedDescription)
                    return
                }
            }
        }
    }
}

/// What Spotlight shows of one bot or group; it is indexed again only when this changes.
struct SpotlightEntry: Equatable {
    struct Face: Equatable { let name: String, symbol: String?, colour: Int, image: Data?, isSuspended: Bool }

    let conversation: BotConversation
    let title: String
    let about: String
    let participants: [AgentRecord]

    var id: UUID { conversation.id }

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.title == b.title && a.about == b.about && a.faces == b.faces
    }

    private var faces: [Face] {
        participants.map { Face(name: $0.displayName, symbol: $0.avatarSymbolName, colour: $0.avatarColorIndex ?? $0.accentSeed,
                                image: $0.avatarImageData, isSuspended: $0.isSuspended()) }
    }

    @MainActor var entity: NoodleConversationEntity {
        var entity = NoodleConversationEntity(conversation)
        entity.name = title
        entity.about = about
        entity.members = conversation.kind == .group ? participants.map(\.displayName) : []
        entity.picture = picture
        return entity
    }

    @MainActor private var picture: Data? {
        let size: CGFloat = 64
        let avatar = conversation.kind == .direct
            ? participants.first.map { AnyView(BotAvatar(agent: $0, size: size, showsShadow: false)) }
            : AnyView(ConversationAvatar(participants: participants, isGroup: true, size: size))
        guard let avatar else { return nil }
        let renderer = ImageRenderer(content: avatar.environment(\.displayScale, 2))
        renderer.scale = 2
        return renderer.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}

extension NoodleStore {
    /// The bots and groups the Shortcuts actions offer.
    var spotlightEntries: [SpotlightEntry] {
        conversations.filter { $0.isShownHere && !isArchived($0) }.map {
            SpotlightEntry(conversation: $0, title: title(for: $0), about: publicDescription(for: $0), participants: shownParticipants(for: $0))
        }
    }
}
