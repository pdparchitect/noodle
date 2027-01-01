// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A complete, consistent answer, shared by the Mac mirror and clients keeping Hub messages directly.
public struct HubReactionBatch: Sendable {
    public let cursor: LinkReactionCursor
    public let reset: Bool
    public let states: [UUID: [LinkReaction]]

    @MainActor fileprivate static func fetch(in remote: UUID, after: LinkReactionCursor?,
                                        using request: @MainActor (LinkRequest) async throws -> LinkResponse,
                                        current: () -> Bool) async throws -> HubReactionBatch? {
        var restarted = false
        var next: String?
        var seen = Set<String>()
        var states = [UUID: [LinkReaction]]()
        var cursor: LinkReactionCursor?
        var reset = false
        while true {
            try Task.checkCancellation()
            let query = LinkReactionSync(conversationID: remote, after: after, continuation: next)
            guard case .reactionPage(let page) = try await request(.reactionSync(query)) else {
                throw LinkError("The Hub sent an unexpected answer.")
            }
            try Task.checkCancellation()
            guard current() else { return nil }
            if let previous = cursor, previous != page.cursor || reset != page.reset {
                // A restore during paging can invalidate the snapshot. Restart once
                // from the saved position without combining two different histories.
                guard !restarted else { throw LinkError("The Hub changed the reaction history. Try again.") }
                restarted = true
                states.removeAll()
                seen.removeAll()
                cursor = nil
                next = nil
                continue
            }
            cursor = page.cursor
            reset = page.reset
            for item in page.items { states[item.messageID, default: []].append(contentsOf: item.reactions) }
            guard let continuation = page.continuation else {
                return HubReactionBatch(cursor: page.cursor, reset: reset, states: states)
            }
            guard seen.insert(continuation).inserted else { throw LinkError("The Hub repeated a reaction page.") }
            next = continuation
        }
    }
}

/// A live edit can invalidate an entire page containing unrelated changes. Retry once from the same
/// saved position, including when the edit arrived while reading local messages. A newer comparison or
/// removal takes ownership instead. A second live edit leaves the cursor for the next listing.
@MainActor public final class HubReactionComparisons {
    private final class Attempt { var changed = false }
    private var active: [UUID: Attempt] = [:]

    public init() {}

    public func changed(_ id: UUID) { active[id]?.changed = true }
    public func forget(_ id: UUID) { active[id] = nil }

    public func sync<Snapshot>(in id: UUID, after: LinkReactionCursor?,
                               using request: @MainActor (LinkRequest) async throws -> LinkResponse,
                               read: @MainActor () async throws -> Snapshot,
                               apply: (HubReactionBatch, Snapshot) throws -> Void) async throws {
        let attempt = Attempt()
        active[id] = attempt
        defer { if active[id] === attempt { active[id] = nil } }
        for _ in 0..<2 {
            attempt.changed = false
            let batch = try await HubReactionBatch.fetch(in: id, after: after, using: request,
                                                         current: { self.active[id] === attempt && !attempt.changed })
            guard active[id] === attempt else { return }
            guard let batch, !attempt.changed else { continue }
            let snapshot = try await read()
            try Task.checkCancellation()
            guard active[id] === attempt else { return }
            guard !attempt.changed else { continue }
            try apply(batch, snapshot)
            return
        }
    }
}

/// Keep the position actually applied to each conversation separate from the one in its latest listing.
@MainActor public final class HubReactionSync {
    public private(set) var cursors: [UUID: LinkReactionCursor]
    private let comparisons = HubReactionComparisons()

    public init(cursors: [UUID: LinkReactionCursor] = [:]) { self.cursors = cursors }

    /// A live update or an acknowledged reaction takes priority over a comparison already underway.
    public func changed(_ id: UUID) { comparisons.changed(id) }

    public func forget(_ id: UUID) {
        comparisons.forget(id)
        cursors[id] = nil
    }

    public func load(bots: [LinkBot] = [], groups: [LinkGroup],
                     messages: (UUID) -> [LinkMessage]?, loadPages: ([UUID]) async -> Error?,
                     request: @MainActor (LinkRequest) async throws -> LinkResponse,
                     replace: ([LinkMessage], UUID) -> Void) async -> Error? {
        let listed = bots.map { ($0.conversationID, $0.reactionCursor) } + groups.map { ($0.id, $0.reactionCursor) }
        // A new chat gets current reactions with its first page. Seed before fetching so later changes are never skipped.
        for (id, advertised) in listed where messages(id) == nil { cursors[id] = advertised }
        var failure = await loadPages(listed.map { $0.0 })
        for (id, advertised) in listed {
            guard let advertised, messages(id) != nil, cursors[id] != advertised else { continue }
            do {
                try await comparisons.sync(in: id, after: cursors[id], using: request, read: { messages(id) }) { batch, snapshot in
                    guard var rows = snapshot else { return }
                    var edited = false
                    for index in rows.indices {
                        let state = batch.states[rows[index].id]
                        guard state != nil || batch.reset, rows[index].reactions != (state ?? []) else { continue }
                        rows[index].reactions = state ?? []
                        edited = true
                    }
                    if edited { replace(rows, id) }
                    cursors[id] = batch.cursor
                }
            } catch {
                if failure == nil { failure = error }
                if Task.isCancelled { break }
            }
        }
        return failure
    }
}
