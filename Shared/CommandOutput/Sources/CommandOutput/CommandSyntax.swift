// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// One line of command help. Literal words select a command, <values> and a|b take one word,
/// brackets mark optional arguments and ... marks an option that may be repeated.
public struct CommandSyntax: Sendable {
    public let shape: String
    public let summary: String
    public let path: [String]
    public let arguments: [String]
    fileprivate let options: [String: String]
    fileprivate let repeated: Set<String>
    fileprivate let defaultVerb: Bool

    public init(_ shape: String, _ summary: String) {
        self.shape = shape
        self.summary = summary
        var path = [String](), arguments = [String](), options = [String: String](), repeated = Set<String>()
        var words = shape.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }[...]
        func value(_ word: String) -> Bool { word.hasPrefix("<") || word.contains("|") }
        while let word = words.popFirst() {
            if word.hasPrefix("--") {
                options[word] = words.first.map(value) == true ? words.removeFirst() : ""
                if words.first == "..." { repeated.insert(word); words.removeFirst() }
            } else if value(word) { arguments.append(word) }
            else { path.append(word) }
        }
        self.path = path
        self.arguments = arguments
        self.options = options
        self.repeated = repeated
        self.defaultVerb = shape.contains("[list]")
    }

    public static func help(_ commands: [Self]) -> String {
        func wrap(_ text: String, indent: String) -> String {
            var lines = [String](), line = indent
            for word in text.split(separator: " ") {
                if line.count + word.count > 96 { lines.append(line); line = "      " }
                if line.last != " " { line += " " }
                line += word
            }
            return (lines + [line]).joined(separator: "\n")
        }
        return commands.map { wrap($0.shape, indent: "  ") + "\n" + wrap($0.summary, indent: "      ") }.joined(separator: "\n")
    }
}

#if !os(Windows)
/// A separate, read-only entry point. A Tab never falls through to normal parsing (including
/// password and confirmation prompts). The deadline bounds even a connected but stalled server.
public struct ShellCompletion: Sendable {
    public let program: String
    public let commands: [CommandSyntax]
    public let conflicts: [[String]]

    public init(_ program: String, commands: [CommandSyntax], conflicts: [[String]] = []) {
        self.program = program
        self.commands = commands + [Self.generator]
        self.conflicts = conflicts
    }

    public static let generator = CommandSyntax("completion bash|zsh|fish", "Prints the Tab completion script for this shell.")

    public struct Context: Sendable {
        public let path: [String]
        public let options: [String: String]
        public var configuration: URL? { options["--config"].map { URL(fileURLWithPath: $0) } }
        public var person: String? { options["--person"] }
    }

    public typealias Lookup = @Sendable (String, Context) async throws -> [String]

    public func handle(_ arguments: [String], lookup: @escaping Lookup) {
        if arguments.first == "completion" {
            guard arguments.count == 2, let script = script(for: arguments[1]) else {
                FileHandle.standardError.write(Data("Use \(program) \(Self.generator.shape).\n".utf8))
                exit(64)
            }
            print(script)
            exit(0)
        }
        guard arguments.first == "__complete" else { return }
        guard arguments.count >= 3, let index = Int(arguments[2]) else { exit(0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(250)) { _exit(0) }
        var words = Array(arguments.dropFirst(3))
        if arguments[1] == "bash" { words = words.map(Self.unquote) }
        Task.detached { [words] in
            await write(candidates(words, at: index, lookup: lookup))
            exit(0)
        }
        dispatchMain()
    }

    private func write(_ result: Candidates) {
        // Only this first line is interpreted. Names on subsequent lines are never shell code.
        switch result {
        case .files: print("files")
        case .folders: print("folders")
        case .words(let names):
            print("words")
            for name in names { print(name) }
        }
    }

    public enum Candidates: Equatable, Sendable {
        case files, folders, words([String])
    }

    /// The cursor is a word index, or words.count for a new word. Keep options to its right:
    /// in "tool edit <Tab> --person Ada" it is Ada's tools we want.
    public func candidates(_ words: [String], at cursor: Int, lookup: Lookup) async -> Candidates {
        guard (0...words.count).contains(cursor) else { return .words([]) }
        let current = cursor == words.count ? "" : words[cursor]
        var typed = [String](), used = [String: String]()
        var pending: String?
        let globals = ["--config": "<file>", "--json": ""]
        let all = commands.reduce(into: globals) { $0.merge($1.options) { a, _ in a } }
        var index = 0
        while index < words.count {
            defer { index += 1 }
            if index == cursor { continue }
            let word = words[index]
            if let type = all[word] {
                if type.isEmpty { used[word] = "" }
                else {
                    index += 1
                    if index == cursor { pending = word }
                    else if index < words.count { used[word] = words[index] }
                }
            } else if index < cursor { typed.append(word) }
        }
        var names = [String]()
        let matching = commands.filter { $0.path.starts(with: typed) }
        for item in matching where item.path.count > typed.count { names.append(item.path[typed.count]) }
        let command = commands.first { typed.starts(with: $0.path) }
            ?? matching.first { $0.defaultVerb && typed.count == 1 }
        var allowed = globals
        if let command { allowed.merge(command.options) { a, _ in a } }
        if command?.defaultVerb == true, used.keys.contains(where: { command?.options[$0] != nil }) { names.removeAll() }
        if typed.isEmpty { allowed["--help"] = ""; allowed["-h"] = "" }
        let value: String?
        if let pending {
            names = []
            value = allowed[pending]
        } else {
            let offset = typed.count - (command?.path.count ?? 0)
            value = command.flatMap { $0.arguments.indices.contains(offset) ? $0.arguments[offset] : nil }
            if current.hasPrefix("-") || (names.isEmpty && value == nil && command != nil) {
                names += allowed.keys.filter { option in
                    guard used[option] == nil || command?.repeated.contains(option) == true else { return false }
                    return !conflicts.contains { $0.contains(option) && $0.contains(where: { used[$0] != nil }) }
                }
            }
        }
        if let value, pending != nil || !current.hasPrefix("-") {
            switch value {
            case "<file>": return .files
            case "<folder>": return .folders
            default:
                if value.contains("|") { names += value.split(separator: "|").map(String.init) }
                else if let command {
                    let context = Context(path: command.path, options: used)
                    names += (try? await lookup(value, context)) ?? []
                }
            }
        }
        return .words(Set(names.filter { !$0.isEmpty && $0.hasPrefix(current) && $0.rangeOfCharacter(from: .controlCharacters) == nil }).sorted())
    }

    /// Bash supplies shell spelling in COMP_WORDS. Remove quoting without expanding anything.
    static func unquote(_ word: String) -> String {
        var result = "", quote: Character?, escape = false
        for c in word {
            if escape { result.append(c); escape = false }
            else if c == "\\" && quote != "'" { escape = true }
            else if c == quote { quote = nil }
            else if quote == nil && (c == "'" || c == "\"") { quote = c }
            else { result.append(c) }
        }
        return result
    }
}
#endif
