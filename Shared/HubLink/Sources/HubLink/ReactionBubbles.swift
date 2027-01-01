// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// The bubbles actually drawn by the Mac or phone. A synthetic attachment summary
/// does not count as text. A table counts as a text segment, just as in split().
public struct ReactionBubbles: Sendable {
    public enum Position: Hashable, Sendable {
        case segment(Int)
        case attachment(UUID)
        case files
    }

    private let body: String
    private let layout: MessageTextLayout
    private let segmentCount: Int
    private let attachments: [UUID]
    private let parts: [ReactionPart]

    public init(body: String, layout: MessageTextLayout, segmentCount: Int, attachments: [UUID]) {
        self.body = body
        self.layout = layout
        self.segmentCount = segmentCount
        self.attachments = attachments
        parts = segmentCount > 0 && segmentCount + attachments.count > 1
            ? MessageSegment.reactionParts(in: body, layout: layout) : []
    }

    /// A new reaction on a single bubble still belongs to the whole message.
    public func target(at position: Position) -> ReactionPart? {
        guard segmentCount + attachments.count > 1 else { return nil }
        switch position {
        case .segment(let index):
            guard parts.indices.contains(index), parts[index].text?.contains(where: { !$0.isWhitespace }) == true else { return nil }
            return parts[index]
        case .attachment(let id):
            return attachments.contains(id) ? ReactionPart(attachmentID: id) : nil
        case .files:
            return nil
        }
    }

    /// Only the display position changes. A tap on a badge uses its original part,
    /// even when the local layout combines two quotes or no longer has the file.
    public func position(for part: ReactionPart?) -> Position {
        if let id = part?.attachmentID, attachments.contains(id) { return .attachment(id) }
        if segmentCount > 1, let index = part?.segmentIndex(in: body, layout: layout), index < segmentCount {
            return .segment(index)
        }
        return segmentCount > 0 ? .segment(0) : .files
    }
}
