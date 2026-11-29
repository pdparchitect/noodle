import Foundation

/// One emoji among a message's reactions, with everyone who chose it, as the Mac's badges and Windows' chips show it.
public struct ReactionGroup: Equatable, Sendable {
    public let emoji: String
    public let reactions: [MessageReaction]

    /// Whether the person is among those who chose it.
    public var isMine: Bool { reactions.contains { $0.author == .user } }
}

extension ChatMessage {
    /// Each emoji once, in the order it was first chosen.
    public var reactionGroups: [ReactionGroup] {
        let all = reactions ?? []
        var emojis: [String] = []
        for reaction in all where !emojis.contains(reaction.emoji) { emojis.append(reaction.emoji) }
        return emojis.map { emoji in ReactionGroup(emoji: emoji, reactions: all.filter { $0.emoji == emoji }) }
    }
}
