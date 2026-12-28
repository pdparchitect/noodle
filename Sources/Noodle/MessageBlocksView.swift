// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore
import NoodleRuntimeSettings

/// A message's prose as its blocks: paragraphs, lists with their wrapped lines hanging under the text, and code set
/// apart, at the size each app reads at: Pion's reading column at 14 points, Noodle's bubbles smaller.
struct MessageBlocksView: View {
    let blocks: [MessageBlock]
    var message: ChatMessage?
    var size: CGFloat = 14
    var lineSpacing: CGFloat = 3.5
    /// The space between blocks; items in a list have half of it.
    var spacing: CGFloat = 10
    @Environment(\.mentionableAgents) private var mentionable
    @Environment(\.mentionColour) private var mentionColour

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let text):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(text)
                            .font(.system(size: size - 2, design: .monospaced))
                            .padding(size * 0.85)
                    }
                    .background(Color.secondary.opacity(0.09), in: .rect(cornerRadius: 10, style: .continuous))
                case .text(let text):
                    prose(text)
                case .quote(let text):
                    // Set in, a little dimmer, with a thin bar down its side.
                    prose(text)
                        .foregroundStyle(.secondary)
                        .padding(.leading, size * 0.75)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.secondary.opacity(0.45)).frame(width: 3)
                        }
                case .rule:
                    Rectangle().fill(Color.secondary.opacity(0.35)).frame(height: 1)
                        .padding(.vertical, size * 0.15)
                case .list(let items):
                    // Wrapped lines hang under the item's text, not its marker, with a little air between items.
                    // As wide as the longest number, so "10." fits and every item's text starts at the same place.
                    let widest = items.map(\.marker.count).max() ?? 1
                    let markerWidth = items.contains { $0.marker != "•" } ? size * (0.6 + CGFloat(widest) * 0.58) : size * 0.7
                    VStack(alignment: .leading, spacing: spacing / 2) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: size * 0.43) {
                                Text(item.marker)
                                    .font(.system(size: size).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                    .frame(width: markerWidth, alignment: .trailing)
                                prose(item.text)
                            }
                        }
                    }
                    .padding(.leading, size * 0.15)
                }
            }
        }
    }

    private func prose(_ text: AttributedString) -> some View {
        Text(mentionable.isEmpty ? text : MessageMention.marked(text, agents: mentionable, colour: mentionColour))
            .font(.system(size: size))
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .background { if let message { ConversationAnnotationText(message: message) } }
    }
}

extension EnvironmentValues {
    /// The bots a conversation's messages can name, with @ or by full name, whose names show in colour and open their profile.
    @Entry var mentionableAgents: [AgentRecord] = []
    /// A mention's colour: the app's accent, lightened on a dark window, or white on a message in the accent.
    @Entry var mentionColour: Color = .markInk
}

/// A bot named in a message, as @Name or by its full name, shown as a link to that bot's profile.
enum MessageMention {
    static let scheme = "noodle-mention"

    static func url(for agent: UUID) -> URL { URL(string: "\(scheme):\(agent.uuidString)")! }

    /// The bot a clicked mention names, or nil for any other link.
    static func agent(in url: URL) -> UUID? {
        url.scheme == scheme ? UUID(uuidString: String(url.absoluteString.dropFirst(scheme.count + 1))) : nil
    }

    /// The text with each mention coloured and linked, except inside code or a link already there.
    static func marked(_ text: AttributedString, agents: [AgentRecord], colour: Color) -> AttributedString {
        let plain = String(text.characters)
        var marked = text
        for mention in GroupLead.names(in: plain, among: agents) {
            let start = marked.characters.index(marked.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: mention.range.lowerBound))
            let end = marked.characters.index(start, offsetBy: plain.distance(from: mention.range.lowerBound, to: mention.range.upperBound))
            let range = start..<end
            guard !marked[range].runs.contains(where: { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true }) else { continue }
            marked[range].link = url(for: mention.agent)
            marked[range].foregroundColor = colour
        }
        return marked
    }
}
