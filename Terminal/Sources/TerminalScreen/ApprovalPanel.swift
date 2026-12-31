// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

/// The list above the conversation and the review opened from it. A review belongs to one exact
/// call, never to a position in a list that can change while the person reads it.
public struct ApprovalPanel {
    public struct Row: Equatable {
        public struct ID: Hashable {
            public let hub: ObjectIdentifier
            public let bot: UUID
            public let call: UUID
        }

        public let id: ID
        public let approval: LinkApproval
        let hubName: String
        let botName: String
        let conversation: String

        public init(hub: ObjectIdentifier, hubName: String, bot: UUID, botName: String, conversation: String, approval: LinkApproval) {
            id = ID(hub: hub, bot: bot, call: approval.id)
            self.hubName = hubName
            self.botName = botName
            self.conversation = conversation
            self.approval = approval
        }

        func details(width: Int) -> [String] {
            var lines = wrapped("\(hubName) · \(botName) · Conversation: \(conversation)", width: width)
            lines += wrapped("\(approval.providerTitle) · \(approval.tool)", width: width).map { $0.styled(.bold) }
            if !approval.toolDescription.isEmpty { lines += wrapped(approval.toolDescription, width: width) }
            // Keep every character of the JSON, including spaces inside strings and nested inputs.
            let input = Array(printable(approval.input, lines: true))
            lines.append("Input".styled(.bold))
            lines += fieldLines(input, width: width).map { String(input[$0]) }
            if !approval.reason.isEmpty {
                lines.append(fitted("Bot’s reason", to: width).styled(.bold))
                lines += wrapped(approval.reason, width: width - 2).map { "│ " + $0 }
            }
            return lines
        }
    }

    private var selected: Row?
    private var offset = 0
    private var confirming: Bool?
    // A burst of keys must not decide a call before its details and confirmation have been drawn.
    private var shown = false
    private var sending: Set<Row.ID> = []
    private var announced: Set<Row.ID> = []
    public var reviewing: Bool { selected != nil }

    public init() {}

    /// Returns the calls to announce, once per session even if a Hub reconnects.
    public mutating func refresh(_ rows: [Row]) -> [Row] {
        if let selected, !rows.contains(selected) { select(nil) }
        return rows.filter { announced.insert($0.id).inserted }
    }

    private mutating func select(_ row: Row?) {
        shown = false
        selected = row
        confirming = nil
        offset = 0
    }

    public mutating func open(_ rows: [Row]) { select(rows.first) }
    public mutating func finished(_ id: Row.ID) { sending.remove(id) }

    public mutating func handle(_ key: Key, rows: [Row]) -> (row: Row, approve: Bool)? {
        guard let selected, let index = rows.firstIndex(of: selected) else { select(nil); return nil }
        if let confirming {
            if shown, key == .text("y"), sending.insert(selected.id).inserted {
                select(nil)
                return (selected, confirming)
            }
            self.confirming = nil
            return nil
        }
        switch key {
        case .escape, .control("c"): select(nil)
        case .up: select(rows[max(0, index - 1)])
        case .down: select(rows[min(rows.count - 1, index + 1)])
        case .pageUp, .wheelUp: offset = max(0, offset - 1)
        case .pageDown, .wheelDown: offset += 1
        case .text("a"), .text("d"):
            if shown, !sending.contains(selected.id) {
                confirming = key == .text("a")
                shown = false
            }
        default: break
        }
        return nil
    }

    public mutating func lines(_ rows: [Row], width: Int, height: Int) -> [String] {
        guard !rows.isEmpty, height > 0 else { return [] }
        let index = selected.flatMap { rows.firstIndex(of: $0) } ?? 0
        let limit = max(0, reviewing ? min(height / 3, height - 3) : height - 1)
        let start = max(0, min(index - limit / 2, rows.count - limit))
        let end = min(rows.count, start + limit)
        let count = end - start == rows.count || limit == 0 ? "\(rows.count)" : "\(start + 1)–\(end) of \(rows.count)"
        let hint = reviewing ? "↑↓ choose · PgUp/PgDn scroll · Esc closes" : "Ctrl+R review"
        var lines = [fitted("Approvals (\(count)) · " + hint, to: width).styled(.accent)]
        for i in start..<end {
            let row = rows[i]
            let mark = sending.contains(row.id) ? "… " : "  "
            let origin = row.botName == row.conversation ? row.botName : row.botName + " · " + row.conversation
            let line = fitted(mark + row.approval.action + " · " + origin, to: width)
            lines.append(reviewing && i == index ? line.styled(.inverse) : line)
        }
        guard let selected else { return lines }
        let details = selected.details(width: width)
        let room = max(0, height - lines.count - 1)
        offset = min(offset, max(0, details.count - room))
        lines += details.dropFirst(offset).prefix(room)
        shown = room > 0 && width >= 18
        let keys: String
        if !shown { keys = "Enlarge window" }
        else if sending.contains(selected.id) { keys = "Sending…" }
        else if let confirming { keys = (confirming ? "Approve?" : "Decline?") + " y confirms · any other key cancels" }
        else { keys = "a Approve · d Decline" }
        let more = details.count > room ? " · \(offset + 1)–\(offset + room) of \(details.count)" : ""
        lines += Array(repeating: "", count: room - min(room, details.count))
        lines.append(fitted(keys + more, to: width).styled(.accent))
        return Array(lines.prefix(height))
    }
}
