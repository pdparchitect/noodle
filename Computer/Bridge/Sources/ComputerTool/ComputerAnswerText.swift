// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// An answer from Noodle Computer as a person reads it, which the command line prints unless asked for `--json`:
/// lists as aligned rows, a terminal's output as itself, anything else a line each.
enum ComputerAnswerText {
    static func text(_ answer: [String: Any]) -> String {
        var lines: [String] = []
        var rest = answer
        rest["version"] = nil
        rest["capabilities"] = nil
        if let computers = rest.removeValue(forKey: "computers") as? [[String: Any]] {
            lines.append(computers.isEmpty ? "No computers." : table(computers.map {
                [string($0["name"]), string($0["kind"]), string($0["state"]), string($0["description"]), string($0["id"])]
            }))
        }
        if let templates = rest.removeValue(forKey: "templates") as? [[String: Any]] {
            lines.append(templates.isEmpty ? "No templates." : table(templates.map {
                [string($0["id"]), string($0["name"]), string($0["description"])]
            }))
        }
        if let terminals = rest.removeValue(forKey: "terminals") as? [[String: Any]] {
            lines.append(terminals.isEmpty ? "No terminals open." : table(terminals.map { terminal in
                let state = (terminal["exited"] as? Bool) == true ? "exited" : (terminal["running"] as? Bool) == true ? "running a command" : "idle"
                return [string(terminal["id"]), state, "opened \(string(terminal["opened"]))", "used \(string(terminal["used"]))"]
            }))
        }
        // A terminal's output is shown as it is, with where to read on from.
        if let text = rest.removeValue(forKey: "text") as? String {
            lines.append(text.hasSuffix("\n") ? String(text.dropLast()) : text)
            let offset = rest.removeValue(forKey: "offset").map(string)
            let exited = (rest.removeValue(forKey: "exited") as? Bool) == true
            lines.append("— " + [offset.map { "read on from offset \($0)" }, exited ? "the shell has exited" : nil].compactMap { $0 }.joined(separator: "; "))
        }
        if let idle = rest.removeValue(forKey: "idle") as? [[String: Any]], !idle.isEmpty {
            lines.append("Left unused, stop each you no longer need:\n" + idle.map { "  " + string($0["note"]) }.joined(separator: "\n"))
        }
        if let message = rest.removeValue(forKey: "message") as? String { lines.append(message) }
        for key in rest.keys.sorted() where !(rest[key] is [Any]) && !(rest[key] is [String: Any]) {
            lines.append("\(key): \(string(rest[key]))")
        }
        return lines.isEmpty ? "Done." : lines.joined(separator: "\n")
    }

    private static func string(_ value: Any?) -> String {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        case nil, is NSNull: ""
        default: "\(value!)"
        }
    }

    /// Rows aligned in columns, leaving out a column empty in every row.
    private static func table(_ rows: [[String]]) -> String {
        guard let width = rows.first?.count else { return "" }
        let kept = (0..<width).filter { column in rows.contains { !$0[column].isEmpty } }
        let rows = rows.map { row in kept.map { row[$0] } }
        guard let count = rows.first?.count else { return "" }
        let widths = (0..<count).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            row.enumerated().map { column, text in column == count - 1 ? text : text.padding(toLength: widths[column], withPad: " ", startingAt: 0) }
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }
}
