// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// One emoji among a message's reactions, with everyone who chose it, as the Mac's badges and Windows' chips show it.
public struct ReactionGroup: Equatable, Sendable {
    public let emoji: String
    public let reactions: [MessageReaction]

    /// Whether the person is among those who chose it.
    public var isMine: Bool { reactions.contains { $0.author == .user } }

    /// The reactions offered in a message's menu and when changing one, in two rows, in order, in every app.
    public static let choices = [["❤️", "👍", "👎", "😂", "🎉", "❓"], ["👀", "⏳", "✅", "🙏", "🔥", "💡"]]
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
