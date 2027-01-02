// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What a notification says of a call a bot holds for the person, and whether it may have Approve: only when every part of
/// the call can be read right there. Whatever is not certain leaves Approve to the app, which shows the call in full.
public struct ApprovalNotice: Equatable, Sendable {
    /// The tool and its service, each value of the input under its name on a line of its own, then the bot's reason, as the
    /// bot's words. It names the tool itself, as a notification cuts its title and subtitle short without a sign.
    /// Without Approve, `openText`.
    public let text: String
    /// The same without the reason, never shortened: what has to be readable where Approve can be pressed.
    public let call: String
    /// What to show where Approve is left to the app, as also when a device finds that `text` does not fit there. It says so
    /// before the input, in the first four lines, as a closed notification may show no more.
    public let openText: String
    public let canApprove: Bool

    /// A notification that has Approve shows at most this much of a call, in UTF-8, as wide characters need more room.
    static let longest = 150, mostValues = 3
    /// Of a longer one, and of the bot's reason, this many characters are shown. Of the tool and its service only so many
    /// that they take three lines of 28 characters at most, wherever the lines break, and the next says to open it.
    static let shown = 300, shownReason = 200, shownTool = 28, shownService = 24
    /// A list shows a call in full on its row only up to this much of it, as on a phone that is two lines.
    static let longestRow = 60

    public init(tool: String, providerTitle: String, input: String, reason: String, botName: String) {
        let (values, isWhole) = CallText.read(input)
        let parts = [tool, providerTitle] + values.flatMap { [$0.name, $0.value] }
        func start(_ text: String, _ length: Int) -> String { text.count > length ? text.prefix(length - 1) + "…" : text }
        let name = CallText.line(tool), service = CallText.line(providerTitle), asks = "Asks to run \(name) on \(service)"
        let input = values.map { "\(CallText.line($0.name)): \($0.value.isEmpty ? "(empty)" : CallText.line($0.value))" }.joined(separator: "\n")
        call = input.isEmpty ? asks : "\(asks)\n\(input)"
        canApprove = isWhole && values.count <= Self.mostValues && call.utf8.count <= Self.longest
            && parts.allSatisfy(CallText.isPlain) && ([tool] + values.map(\.name)).allSatisfy(CallText.isName)
        // Hidden characters first, as reading Markdown replaces some of them.
        let why = CallText.line(MessageSegment.notificationText(CallText.visible(reason)))
        let says = why.isEmpty ? [] : ["\(CallText.line(botName)) says: \(start(why, Self.shownReason))"]
        openText = (["Asks to run \(start(name, Self.shownTool)) on \(start(service, Self.shownService))", "Open to see the whole call."]
            + (input.isEmpty ? [] : [start(input, Self.shown)]) + says)
            .joined(separator: "\n")
        text = canApprove ? ([call] + says).joined(separator: "\n") : openText
    }
}

/// The words of a call, with nothing left out that a person could not see.
public enum CallText {
    /// What follows the tool on a call's row in a list when that is the whole call: one short value under its name, or
    /// nothing. Nil for any other, of which a row shows the start. Several calls are approved at once only where each has one.
    public static func row(tool: String, providerTitle: String, input: String) -> String? {
        guard input.utf8.count <= 4 * ApprovalNotice.longestRow else { return nil }
        let notice = ApprovalNotice(tool: tool, providerTitle: providerTitle, input: input, reason: "", botName: "")
        let values = read(input).values
        guard notice.canApprove, values.count <= 1 else { return nil }
        let text = values.first.map { "\($0.name): \($0.value.isEmpty ? "(empty)" : line($0.value))" } ?? ""
        return "\(tool) \(text)".utf8.count <= ApprovalNotice.longestRow ? text : nil
    }

    /// How much there is to read, above a call of several values, so nobody takes the first for all of it.
    public static func count(of values: Int) -> String? { values > 1 ? "\(values) values" : nil }

    /// The input as one line per value, for the person to read before deciding. One that is no JSON object is shown as it is.
    public static func lines(of input: String) -> [(name: String, value: String)] {
        read(input).values.map { (visible($0.name), visible($0.value)) }
    }

    /// The same with the characters as they came, and whether the values are all there is: a name given twice, for example,
    /// has one value here and may have the other for the service.
    static func read(_ input: String) -> (values: [(name: String, value: String)], isWhole: Bool) {
        func json(_ value: Any, _ options: JSONSerialization.WritingOptions = []) -> String? {
            (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, options])).map { String(decoding: $0, as: UTF8.self) }
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else { return ([("input", input)], false) }
        let values = object.keys.sorted().map { key in (key, object[key].flatMap { $0 as? String ?? json($0, .withoutEscapingSlashes) } ?? "") }
        return (values, input == json(object) || input == json(object, .withoutEscapingSlashes))
    }

    /// The text with each character that cannot be seen, or that turns the direction of the text around, as its number, such
    /// as <U+202E>. Line breaks and tabs stay.
    public static func visible(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var shown = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            if isHidden(scalar, after: index > 0 ? scalars[index - 1] : nil, before: index + 1 < scalars.count ? scalars[index + 1] : nil) {
                let number = String(scalar.value, radix: 16, uppercase: true)
                shown.append(contentsOf: "<U+\(String(repeating: "0", count: max(0, 4 - number.count)))\(number)>".unicodeScalars)
            } else if scalar != "\r" { shown.append(scalar) }
        }
        return String(shown)
    }

    /// On one line, so no value can look like the next one.
    static func line(_ text: String) -> String {
        visible(text).replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "\t", with: " ")
    }

    /// Whether the text reads as it is: nothing in it is hidden, and nothing runs from right to left, which can change the
    /// order of what stands beside it.
    static func isPlain(_ text: String) -> Bool {
        visible(text).unicodeScalars.elementsEqual(text.unicodeScalars) && !text.unicodeScalars.contains {
            switch $0.value {
            case 0x590...0x8FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
            default: false
            }
        }
    }

    /// Whether a name is one such as tools have, so it cannot pass for a value or a second line.
    static func isName(_ text: String) -> Bool { text.wholeMatch(of: #/[A-Za-z0-9_.\-]{1,64}/#) != nil }

    private static func isHidden(_ scalar: Unicode.Scalar, after: Unicode.Scalar?, before: Unicode.Scalar?) -> Bool {
        func isEmoji(_ scalar: Unicode.Scalar?) -> Bool { scalar.map { $0.properties.isEmoji && !$0.isASCII || $0 == "\u{FE0F}" } ?? false }
        switch scalar {
        case "\n", "\t": return false
        // A line break as Windows writes it.
        case "\r": return before != "\n"
        // What an emoji is made of.
        case "\u{FE0E}", "\u{FE0F}": return after?.properties.isEmoji != true
        case "\u{200D}": return !(isEmoji(after) && isEmoji(before))
        // An empty Braille cell looks like a space.
        case "\u{2800}": return true
        default: break
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return true
        default: return scalar.properties.isDefaultIgnorableCodePoint
        }
    }
}
