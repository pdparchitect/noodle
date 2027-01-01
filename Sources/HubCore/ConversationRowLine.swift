// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore

extension ConversationRowDetail {
    /// The plain start of the latest message anyone but the system said, for the line under a row's name.
    public static func latestMessage(in messages: [ChatMessage]) -> String {
        guard let message = messages.last(where: { $0.author != .system }) else { return "No messages yet" }
        if let request = message.toolRequest { return request.rowPreview }
        return MarkdownPlainText.convert(MessageSegment.previewText(message.body))
    }

    /// The line under a conversation's name: a bot's own conversation speaks for the bot, with its description and
    /// status, or else the start of its latest reply; a group uses its own description.
    public func line(for conversation: BotConversation, agent: AgentRecord?, messages: [ChatMessage],
                     latestMessage: String) -> String {
        line(isGroup: conversation.kind == .group,
             description: agent?.publicDescription ?? conversation.publicDescription,
             status: agent?.status,
             latestReply: {
                 agent.flatMap { agent in
                     WidgetBots.statusLine(status: nil, messages: messages, agentID: agent.id) {
                         MarkdownPlainText.convert(MessageSegment.previewText($0))
                     }
                 }
             },
             latestMessage: latestMessage)
    }
}
