// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

/// A terminal must show even the scalars inside a grapheme, such as a joiner between emoji.
private func visible(_ text: String) -> String {
    var result = ""
    for scalar in text.unicodeScalars {
        let properties = scalar.properties
        switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            break
        case .spaceSeparator where scalar != " ":
            break
        default:
            if !properties.isDefaultIgnorableCodePoint {
                result.unicodeScalars.append(scalar)
                continue
            }
        }
        result += String(format: "<U+%04X>", scalar.value)
    }
    return result
}

/// Show the strings a tool receives, including escapes inside nested arrays and object keys.
/// Quote them so that a string containing punctuation cannot look like another input field.
private func decodedValue(_ value: Any) -> String {
    if let string = value as? String {
        let escaped = visible(string).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
    if let array = value as? [Any] { return "[" + array.map(decodedValue).joined(separator: ", ") + "]" }
    if let object = value as? [String: Any] {
        let fields = object.sorted { $0.key < $1.key }.map { decodedValue($0.key) + ": " + decodedValue($0.value) }
        return "{" + fields.joined(separator: ", ") + "}"
    }
    // JSON numbers, booleans and null.
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed) else { return "" }
    return String(decoding: data, as: UTF8.self)
}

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
            func exactLines(_ text: String) -> [String] {
                let chars = text.map(String.init)
                return fieldLines(chars, width: width).map { chars[$0].joined() }
            }
            var lines = exactLines(visible("\(hubName) · \(botName) · Conversation: \(conversation)"))
            lines += exactLines(visible("\(approval.providerTitle) · \(approval.tool)")).map { $0.styled(.bold) }
            if !approval.toolDescription.isEmpty { lines += exactLines(visible(approval.toolDescription)) }
            if let input = try? JSONSerialization.jsonObject(with: Data(approval.input.utf8), options: .fragmentsAllowed) {
                lines.append(fitted("Decoded input", to: width).styled(.bold))
                if let fields = input as? [String: Any], !fields.isEmpty {
                    for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
                        lines += exactLines(decodedValue(key) + ": " + decodedValue(value))
                    }
                } else {
                    lines += exactLines(decodedValue(input))
                }
            }
            lines.append(fitted("Original input", to: width).styled(.bold))
            lines += exactLines(visible(approval.input))
            if !approval.reason.isEmpty {
                lines.append(fitted("Bot’s reason", to: width).styled(.bold))
                lines += wrapped(visible(approval.reason), width: width - 2).map { "│ " + $0 }
            }
            return lines
        }
    }

    private var selected: Row?
    private var offset = 0
    private var confirming: Bool?
    // A burst of keys must not decide a call before its details and confirmation have been drawn.
    private var shown = false
    private var reachedEnd = false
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
        reachedEnd = false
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
            if shown, (key == .text("d") || reachedEnd), !sending.contains(selected.id) {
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
            let line = fitted(mark + visible(row.approval.action + " · " + origin), to: width)
            lines.append(reviewing && i == index ? line.styled(.inverse) : line)
        }
        guard let selected else { return lines }
        let details = selected.details(width: width)
        let room = max(0, height - lines.count - 1)
        offset = min(offset, max(0, details.count - room))
        lines += details.dropFirst(offset).prefix(room)
        shown = room > 0 && width >= 18
        // Scrolling alone is insufficient: the final line must have made it into a frame.
        if shown, offset + room >= details.count { reachedEnd = true }
        let keys: String
        if !shown { keys = "Enlarge window" }
        else if sending.contains(selected.id) { keys = "Sending…" }
        else if let confirming { keys = (confirming ? "Approve?" : "Decline?") + " y confirms · any other key cancels" }
        else if !reachedEnd {
            keys = width >= 48 ? "PgDn to end to approve · d Decline · Esc closes" : "PgDn ↓ · d Decline · Esc closes"
        } else { keys = "a Approve · d Decline" }
        let more = details.count > room ? " · \(offset + 1)–\(offset + room) of \(details.count)" : ""
        lines += Array(repeating: "", count: room - min(room, details.count))
        lines.append(fitted(keys + more, to: width).styled(.accent))
        return Array(lines.prefix(height))
    }
}
