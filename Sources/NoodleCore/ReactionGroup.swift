// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import struct HubWire.ReactionPart

/// One emoji among a message's reactions, with everyone who chose it, as the Mac's badges and Windows' chips show it.
public struct ReactionGroup: Equatable, Sendable {
    public let emoji: String
    public let reactions: [MessageReaction]

    public var part: ReactionPart? { reactions.first?.part }

    /// Whether the person is among those who chose it.
    public var isMine: Bool { reactions.contains { $0.author == .user } }

    /// The reactions offered in a message's menu and when changing one, in two rows, in order, in every app.
    public static let choices = [["❤️", "👍", "👎", "😂", "🎉", "❓"], ["👀", "⏳", "✅", "🙏", "🔥", "💡"]]
}

extension ChatMessage {
    /// Each emoji once per target, in the order it was first chosen.
    public var reactionGroups: [ReactionGroup] {
        struct Target: Hashable {
            let emoji: String
            let part: ReactionPart?
        }
        var order: [Target] = []
        var groups: [Target: [MessageReaction]] = [:]
        for reaction in reactions ?? [] {
            let target = Target(emoji: reaction.emoji, part: reaction.part)
            if groups[target] == nil { order.append(target) }
            groups[target, default: []].append(reaction)
        }
        return order.map { ReactionGroup(emoji: $0.emoji, reactions: groups[$0] ?? []) }
    }
}
