// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink

struct WatchFilter {
    let bot: UUID?
    let kind: String?
    let mention: String?
    let match: String?

    init(script: Script, members: [LinkBot]) throws {
        if let name = script.options["--bot"] {
            bot = try Script.choose(members, named: name, kind: "bot", id: { $0.id.uuidString }, name: { $0.draft.name }).id
        } else { bot = nil }
        kind = script.options["--kind"]
        mention = script.options["--mention"]
        match = script.options["--match"]
    }

    func accepts(_ message: LinkMessage) -> Bool {
        if kind == "phase" { return false }
        if let bot, message.author != .bot(bot) { return false }
        if let mention, !LinkMention.mentions(message.body, name: mention) { return false }
        if let match, !message.body.localizedCaseInsensitiveContains(match) { return false }
        return true
    }

    func accepts(phaseOf id: UUID) -> Bool {
        kind != "message" && mention == nil && match == nil && (bot == nil || bot == id)
    }
}

private struct WatchEvent: Encodable {
    let kind: String
    let conversationID: UUID
    var position: Int?
    var message: LinkMessage?
    var botID: UUID?
    var phase: LinkBotPhase?
    var warning: String?
}

extension HubScript {
    /// Pairing.subscribe waits for the Hub's acknowledgement. Read from the previous position after
    /// subscribing, so a change between the page and the subscription can't strand a message.
    func watch(_ thread: HubThread, catalog: Catalog) async throws {
        let id = thread.conversationID
        let filter = try WatchFilter(script: script, members: catalog.members(thread))
        var position = try await page(id, limit: 1).count
        var members = Set(catalog.members(thread).map(\.id))
        var waiting = false
        var delay = 1

        func emit(_ event: WatchEvent) throws { try output.write(event, lines: []) }

        func catchUp() async throws {
            while true {
                let batch = try await page(id, after: position)
                if batch.count < position || (batch.start ?? position) != position {
                    try emit(WatchEvent(kind: "gap", conversationID: id, position: position,
                                        warning: "History changed. Some events may be missing."))
                    position = batch.count
                    return
                }
                for message in batch.messages {
                    if filter.accepts(message) {
                        try emit(WatchEvent(kind: "message", conversationID: id, position: position, message: message))
                    }
                    position += 1
                }
                if position >= batch.count { return }
                guard !batch.messages.isEmpty else { throw Self.unexpected }
            }
        }

        func updateMembers() async throws {
            let latest = try await self.catalog()
            let current = try latest.thread(id.uuidString)
            guard current.conversationID == id else { throw ScriptFailure.missing("The conversation is no longer available.") }
            members = Set(latest.members(current).map(\.id))
        }

        while !Task.isCancelled {
            do {
                let events = try await pairing.subscribe()
                if waiting { try await updateMembers() }
                try emit(WatchEvent(kind: waiting ? "reconnected" : "ready", conversationID: id, position: position))
                waiting = false
                try await catchUp()
                for try await event in events {
                    delay = 1
                    switch event {
                    case .conversationChanged(let conversation, let count) where conversation == id && count > position:
                        try await catchUp()
                    case .messageChanged(let message) where message.conversationID == id && filter.accepts(message):
                        try emit(WatchEvent(kind: "message", conversationID: id, message: message))
                    case .botPhase(let bot, let phase) where members.contains(bot) && filter.accepts(phaseOf: bot):
                        try emit(WatchEvent(kind: "phase", conversationID: id, botID: bot, phase: phase))
                    case .botsChanged, .groupsChanged: try await updateMembers()
                    default: break
                    }
                }
            } catch let failure as ScriptFailure {
                throw failure
            } catch let error as LinkError where !error.isUnreachable {
                throw error
            } catch {
                try Task.checkCancellation()
            }
            if !waiting {
                try emit(WatchEvent(kind: "gap", conversationID: id, position: position,
                                    warning: "Connection lost. Some events may be missing. Reconnecting…"))
                waiting = true
            }
            pairing.reconnect()
            try await Task.sleep(for: .seconds(delay))
            delay = min(30, delay * 2)
        }
    }
}
