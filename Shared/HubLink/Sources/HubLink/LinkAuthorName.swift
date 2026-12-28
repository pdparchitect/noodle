// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Who wrote a message in a Hub's conversation, by name, as every device shows it: the person, one of the Hub's bots,
/// or a bot one of the person's devices runs in a group, such as one on their Mac.
public enum LinkAuthorName {
    /// A group's messages keep only their bot's ID, so a bot no longer on this Hub, deleted or moved to another, shows
    /// by this name and a stand-in picture.
    public static let departedBot = "Deleted bot"

    /// `bots` are the Hub's; `hosted` the bots the person's devices run, as groups and the Hub list them. In a bot's
    /// own conversation, a bot not found is that bot, and `conversation` names it; the Hub's own notices go by it too.
    public static func of(_ message: LinkMessage, bots: [LinkBot], hosted: [LinkHostedMember], conversation: String,
                          isGroup: Bool) -> String {
        switch message.author {
        case .you: "You"
        case .bot(let id): bot(id, bots: bots, hosted: hosted) ?? (isGroup ? departedBot : conversation)
        case .system: conversation
        }
    }

    /// The bot `id`'s name, when it is still the Hub's or one of the person's devices runs it.
    public static func bot(_ id: UUID, bots: [LinkBot], hosted: [LinkHostedMember]) -> String? {
        bots.first { $0.id == id }?.draft.name ?? hosted.first { $0.id == id }?.draft.name
    }
}
