// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

extension LinkBotPhase {
    /// The phase in a few words, as a status line shows it.
    public var name: String {
        switch self {
        case .offline: "offline"
        case .starting: "starting"
        case .ready: "ready"
        case .working: "working…"
        case .failed: "needs a kick"
        }
    }
}

extension LinkBot {
    /// What the bot is doing, as the apps show it beside its name: why it is paused, or else its phase and the line
    /// it set itself. Nil when the Hub says nothing of either.
    public var activity: String? { activity() }

    /// The same at `now`: a suspension that has not ended comes first, with when it ends.
    public func activity(now: Date = Date()) -> String? {
        if let until = suspendedUntil, until > now {
            return until == .distantFuture ? "Suspended" : "Suspended until \(until.formatted(date: .abbreviated, time: .shortened))"
        }
        let parts = pause.map { [$0.shown(now: now)] } ?? [phase?.name, status].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Whether it is working on a turn, which a person can stop.
    public var isWorking: Bool { phase == .working && pause == nil }
}

extension HubChats {
    /// The reactions a person picks from, in the order offered.
    public static let reactions = ["👍", "❤️", "😂", "🎉", "👀", "❓"]

    /// Whether a message should notify the person: a notice from the Hub's admin always, as it is addressed to them;
    /// a bot's message always in its own conversation, in a group as it is set to, Mentions Only when it names them.
    public func notifies(_ message: LinkMessage, in thread: HubThread) -> Bool {
        if message.isAdminNotice { return true }
        guard case .bot = message.author else { return false }
        switch notifications(of: thread) {
        case .muted: return false
        case .mentions:
            let name = pairing.status?.userName ?? pairing.hub?.userName ?? ""
            return !name.isEmpty && LinkMention.mentions(message.body, name: name)
        default: return true
        }
    }
}

extension HubList {
    /// How many bots and groups have replies not read yet, as a badge counts them.
    public var unreadCount: Int { chats.reduce(0) { count, chats in count + chats.listedThreads.filter(chats.countsAsUnread).count } }
}
