import Foundation

/// Who hears a person's new message in a group first: the lead, and any bot the message names with an
/// @mention, straight away; the others a few seconds later, so they read what the lead did before replying.
public enum GroupLead {
    /// How long the others wait.
    public static let headStart: Duration = .seconds(3)

    /// The participants split into those woken now and those woken after the head start. Everyone is woken
    /// now in a group without a lead, and in direct conversations.
    public static func wakeOrder(_ participants: [AgentRecord], in conversation: BotConversation,
                                 body: String) -> (now: [AgentRecord], later: [AgentRecord]) {
        guard let lead = conversation.lead, participants.contains(where: { $0.id == lead }) else {
            return (participants, [])
        }
        let named = mentioned(in: body, among: participants)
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

    /// Where the text names each bot, in order, so a message can show its mentions as the bots it wakes. Where one name
    /// starts another, as Lucky and Lucky Starling, the longer one is the mention.
    public static func mentions(in text: String, among agents: [AgentRecord]) -> [(range: Range<String.Index>, agent: UUID)] {
        var kept: [(range: Range<String.Index>, agent: UUID)] = []
        for found in every(in: text, among: agents).sorted(by: {
            $0.range.lowerBound != $1.range.lowerBound ? $0.range.lowerBound < $1.range.lowerBound : $0.range.upperBound > $1.range.upperBound
        }) where !kept.contains(where: { $0.range.overlaps(found.range) }) {
            kept.append(found)
        }
        return kept
    }

    private static func every(in text: String, among agents: [AgentRecord]) -> [(range: Range<String.Index>, agent: UUID)] {
        agents.flatMap { agent -> [(range: Range<String.Index>, agent: UUID)] in
            let name = agent.displayName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return [] }
            var found: [(range: Range<String.Index>, agent: UUID)] = []
            var searchRange = text.startIndex..<text.endIndex
            while let match = text.range(of: "@" + name, options: [.caseInsensitive], range: searchRange) {
                if match.upperBound == text.endIndex || !(text[match.upperBound].isLetter || text[match.upperBound].isNumber) {
                    found.append((match, agent.id))
                }
                searchRange = match.upperBound..<text.endIndex
            }
            return found
        }
    }
}
