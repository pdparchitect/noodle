// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension LinkToolRequest {
    public var rowPreview: String {
        state == .waiting && expiresAt > Date() ? "Wants to Use \(name)" : "Asked to use \(name)"
    }
}

/// What the line under a bot's or group's name in the conversation list says.
public enum ConversationRowDetail: String, CaseIterable, Identifiable, Sendable {
    case latestMessage, description, status

    public static let key = "sidebarRowDetail"
    public static let standard = Self.latestMessage
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .latestMessage: "Latest Message"
        case .description: "Description"
        case .status: "Status"
        }
    }

    /// The choice as a sidebar menu offers it.
    public var menuName: String { "Show \(name)" }

    /// The line for a row: its latest message, or what the bot or group is for, or, as the widgets say, the status
    /// the bot set or else the start of its own latest reply. A group has a status per bot, so it keeps its latest
    /// message, as does a row without the other line.
    public func line(isGroup: Bool, description: String?, status: String?, latestReply: () -> String?,
                     latestMessage: String) -> String {
        func shown(_ text: String?) -> String? {
            guard let text else { return nil }
            let plain = MarkdownPlainText.convert(text)
            guard !plain.isEmpty else { return nil }
            return plain
        }
        let latestMessage = MarkdownPlainText.convert(latestMessage)
        switch self {
        case .latestMessage: return latestMessage
        case .description: return shown(description) ?? latestMessage
        case .status: return isGroup ? latestMessage : shown(status) ?? shown(latestReply()) ?? latestMessage
        }
    }

    /// The line for a conversation on a Hub, from the messages the device has of it: what was last said, leaving out
    /// the Hub's own notices, such as a bot being back on its first harness, or else what the bot or group is for.
    /// `preview` gives a message's one-line preview.
    public func line(isGroup: Bool, about: String, status: String?, messages: [LinkMessage],
                     preview: (String) -> String = MessageSegment.previewText) -> String {
        line(isGroup: isGroup, description: about, status: status,
             latestReply: {
                 messages.last { if case .bot = $0.author { true } else { false } }
                     .map { ($0.toolRequest?.rowPreview ?? preview($0.body)).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
             },
             latestMessage: messages.last { $0.author != .system }.map { $0.toolRequest?.rowPreview ?? preview($0.body) } ?? about)
    }
}
