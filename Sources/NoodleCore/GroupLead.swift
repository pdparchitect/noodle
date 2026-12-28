// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Who hears a person's new message in a group first: the lead, and any bot the message names, with an
/// @mention or by its full name, straight away; the others a few seconds later, so they read what the lead did
/// before replying.
public enum GroupLead {
    /// How long the others wait.
    public static let headStart: Duration = .seconds(5)

    /// The participants split into those woken now and those woken after the head start. Everyone is woken
    /// now in a group without a lead, and in direct conversations.
    public static func wakeOrder(_ participants: [AgentRecord], in conversation: BotConversation,
                                 body: String) -> (now: [AgentRecord], later: [AgentRecord]) {
        guard let lead = conversation.lead, participants.contains(where: { $0.id == lead }) else {
            return (participants, [])
        }
        let named = Set(names(in: body, among: participants).map(\.agent))
        let now = participants.filter { $0.id == lead || named.contains($0.id) }
        let later = participants.filter { $0.id != lead && !named.contains($0.id) }
        return (now, later)
    }

    public static func interruptionTargets(_ agents: [AgentRecord], in conversation: BotConversation,
                                           body: String) -> Set<UUID> {
        if conversation.kind == .group { return mentioned(in: body, among: agents) }
        return Set(agents.map(\.id))
    }

    /// The bots the text names as @Name, the whole name followed by anything but a letter or digit.
    public static func mentioned(in text: String, among agents: [AgentRecord]) -> Set<UUID> {
        Set(every(in: text, among: agents).map(\.agent))
    }

    /// Where the text names each bot, in order, so a message can show who it addresses: each @Name, and each full name
    /// without the @ written as the bot's name is, as whole words. Only the @ interrupts. Where one name starts another,
    /// as Lucky and Lucky Starling, the longer one counts.
    public static func names(in text: String, among agents: [AgentRecord]) -> [(range: Range<String.Index>, agent: UUID)] {
        var kept: [(range: Range<String.Index>, agent: UUID)] = []
        for found in (every(in: text, among: agents) + every(in: text, among: agents, at: "")).sorted(by: {
            $0.range.lowerBound != $1.range.lowerBound ? $0.range.lowerBound < $1.range.lowerBound : $0.range.upperBound > $1.range.upperBound
        }) where !kept.contains(where: { $0.range.overlaps(found.range) }) {
            kept.append(found)
        }
        return kept
    }

    /// Each `at` and name, whatever the case with the @, as written without it; then anything but a letter or digit.
    private static func every(in text: String, among agents: [AgentRecord], at: String = "@") -> [(range: Range<String.Index>, agent: UUID)] {
        agents.flatMap { agent -> [(range: Range<String.Index>, agent: UUID)] in
            let name = agent.displayName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return [] }
            var found: [(range: Range<String.Index>, agent: UUID)] = []
            var searchRange = text.startIndex..<text.endIndex
            while let match = text.range(of: at + name, options: at.isEmpty ? [] : [.caseInsensitive], range: searchRange) {
                let before = match.lowerBound == text.startIndex ? nil : text[text.index(before: match.lowerBound)]
                let after = match.upperBound == text.endIndex ? nil : text[match.upperBound]
                if !(after.map { $0.isLetter || $0.isNumber } ?? false),
                   at == "@" || !(before.map { $0.isLetter || $0.isNumber || $0 == "@" } ?? false) {
                    found.append((match, agent.id))
                }
                searchRange = match.upperBound..<text.endIndex
            }
            return found
        }
    }
}

/// Reply, from a member's profile in a group, in every app: the message starts by addressing them.
public enum ComposerReply {
    public static func addressing(_ name: String, draft: String) -> String { "\(name), " + draft }
}
