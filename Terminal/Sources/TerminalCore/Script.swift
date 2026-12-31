// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

package enum ScriptFailure: Error {
    case usage(String), refused(String), missing(String), unpaired, unreachable(String)

    package var code: Int32 {
        switch self {
        case .usage: 64
        case .refused: 2
        case .missing: 3
        case .unpaired: 4
        case .unreachable: 5
        }
    }

    package var message: String {
        switch self {
        case .usage(let text), .refused(let text), .missing(let text), .unreachable(let text): text
        case .unpaired: "No paired Hub. Run noodle interactively to join one first."
        }
    }

    package static func failure(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        if let link = error as? LinkError, !link.isUnreachable { return .refused(link.message) }
        return .unreachable(error.localizedDescription)
    }
}

package struct Script {
    enum Command: String {
        case hubs, bots, groups, messages, status, approvals, watch, send, kick
    }
    let command: Command
    let target: String?
    let text: String?
    let files: [String]
    let json: Bool
    let options: [String: String]
    var limit: Int { options["--limit"].flatMap(Int.init) ?? 50 }
    var before: Int? { options["--before"].flatMap(Int.init) }
    var after: Int? { options["--after"].flatMap(Int.init) }

    package init(_ arguments: [String]) throws {
        var values: [String: String] = [:], words: [String] = []
        var attachments: [String] = []
        var literal = false, json = false
        var args = arguments.makeIterator()
        while let word = args.next() {
            if literal || word == "-" || !word.hasPrefix("-") { words.append(word); continue }
            if word == "--" { literal = true; continue }
            if word == "--json" { json = true; continue }
            if word == "--attach" {
                guard let path = args.next(), !path.isEmpty, !path.hasPrefix("--") else {
                    throw ScriptFailure.usage("Supply a file after --attach.")
                }
                attachments.append(path)
                continue
            }
            guard ["--hub", "--limit", "--before", "--after", "--bot", "--kind", "--mention", "--match"].contains(word),
                  values[word] == nil, let value = args.next(), !value.isEmpty, !value.hasPrefix("--") else {
                throw ScriptFailure.usage("Unknown, repeated or incomplete option \(word). See noodle --help.")
            }
            values[word] = value
        }
        let unsupported = ScriptFailure.usage("Unsupported command. Run noodle interactively for setup or approvals. See noodle --help.")
        guard let name = words.first, let command = Command(rawValue: name) else { throw unsupported }
        guard command == .send || attachments.isEmpty else { throw ScriptFailure.usage("Only send accepts --attach.") }
        var allowed = ["--hub"]
        switch command {
        case .hubs:
            guard words.count == 1 else { throw unsupported }
        case .bots, .groups, .approvals:
            guard words.count == 2, words[1] == "ls" else { throw unsupported }
        case .send:
            guard (2...3).contains(words.count), !words[1].isEmpty else {
                throw ScriptFailure.usage("Use noodle send TARGET [TEXT|-] [--attach FILE].")
            }
        case .kick:
            guard words.count == 2, !words[1].isEmpty else { throw ScriptFailure.usage("Use noodle kick BOT.") }
        case .messages, .status, .watch:
            guard words.count == 2, !words[1].isEmpty else { throw ScriptFailure.usage("Supply one bot or group name or ID.") }
            if command == .messages {
                allowed += ["--limit", "--before", "--after"]
                guard values["--before"] == nil || values["--after"] == nil else {
                    throw ScriptFailure.usage("Choose either --before or --after.")
                }
                for key in ["--before", "--after", "--limit"] {
                    guard let value = values[key] else { continue }
                    guard let n = Int(value), key == "--limit" ? (1...100).contains(n) : (0...Int.max - 100).contains(n) else {
                        throw ScriptFailure.usage("Use a nonnegative page position and a limit from 1 to 100.")
                    }
                }
            } else if command == .watch {
                allowed += ["--bot", "--kind", "--mention", "--match"]
                if let kind = values["--kind"], !["message", "phase"].contains(kind) {
                    throw ScriptFailure.usage("Use --kind message or --kind phase.")
                }
            }
        }
        if let key = values.keys.first(where: { !allowed.contains($0) }) {
            throw ScriptFailure.usage("\(key) is not an option for \(name).")
        }
        self.command = command
        options = values
        self.json = json || command == .watch
        target = words.dropFirst().first
        text = words.count == 3 ? words[2] : nil
        files = attachments
    }

    /// Names are exact apart from case. A stable ID takes precedence over a name that looks like one.
    static func choose<T>(_ items: [T], named query: String?, kind: String, id: (T) -> String, name: (T) -> String) throws -> T {
        var found = items
        if let query {
            found = items.filter { id($0).caseInsensitiveCompare(query) == .orderedSame }
            if found.isEmpty { found = items.filter { name($0).caseInsensitiveCompare(query) == .orderedSame } }
        }
        guard let first = found.first else { throw ScriptFailure.missing("No matching \(kind): \(query ?? "").") }
        guard found.count == 1 else {
            let choices = found.map { "\(name($0)) (\(id($0)))" }.joined(separator: ", ")
            throw ScriptFailure.usage("Choose one \(kind) by ID\(kind == "Hub" ? " with --hub" : ""): \(choices)")
        }
        return first
    }
}

package struct ScriptOutput {
    let json: Bool

    /// Like the approval screen, inspect every scalar, even a joiner inside an emoji.
    /// JSON escapes keep the original value when decoded, including in a stream displayed on a terminal.
    package static func visible(_ text: String, json: Bool = false) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let properties = scalar.properties
            switch properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: break
            case .spaceSeparator where scalar != " ": break
            default:
                if !properties.isDefaultIgnorableCodePoint {
                    result.unicodeScalars.append(scalar)
                    continue
                }
            }
            if json {
                for unit in String(scalar).utf16 { result += String(format: "\\u%04X", unit) }
            } else {
                result += String(format: "<U+%04X>", scalar.value)
            }
        }
        return result
    }

    func write<T: Encodable>(_ value: T, lines: @autoclosure () -> [String]) throws {
        let text: String
        if json {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .millisecondsSince1970
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            text = Self.visible(String(decoding: try encoder.encode(value), as: UTF8.self), json: true)
        } else {
            let rows = lines()
            guard !rows.isEmpty else { return }
            text = rows.map { Self.visible($0) }.joined(separator: "\n")
        }
        do { try FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8)) }
        catch { throw ScriptFailure.refused("Unable to write output.") }
    }
}
