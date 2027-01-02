// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import HubCore

/// What noodlectl's admin commands share: their words read one way, sent to the running server as one of
/// `HubAdministration`'s commands, and its answer said back.
public enum AdminCommandLine {
    /// Whether this run of noodlectl was asked for `--json`: a document for each answer, and the error object.
    nonisolated(unsafe) public static var json = false

    /// Sends what `parse` makes of the words; `render` says a list, or else the answer's sentence is said. With
    /// `--json`, the answer's own fields are the document. `before` can ask the server something first, and stop.
    static func run(socket: URL, say: (String) -> Void, complain: (String) -> Void,
                    parse: () throws -> HubAdminCommand, before: (HubAdminCommand) throws -> Void = { _ in },
                    render: (HubAdminAnswer) -> String?) -> Int32 {
        let command: HubAdminCommand
        switch parsed(parse, complain: complain) {
        case .success(let parsed): command = parsed
        case .failure(let failure): return failure.status
        }
        do {
            try before(command)
            let answer = try ServerControl.admin(command, socket: socket)
            if json { say(try CommandOutput.document(answer)) } else if let text = render(answer) ?? answer.message { say(text) }
            return 0
        } catch let stopped as AdminWords.Usage {
            return fail(stopped.message, code: .refused, complain: complain)
        } catch {
            return fail(error, complain: complain)
        }
    }

    struct Failed: Error { let status: Int32 }

    /// What `parse` makes of the words, or the status after saying how they were wrong.
    static func parsed(_ parse: () throws -> HubAdminCommand, complain: (String) -> Void) -> Result<HubAdminCommand, Failed> {
        do { return .success(try parse()) } catch let usage as AdminWords.Usage {
            return .failure(Failed(status: fail(usage.message, code: usage.code == 64 ? .invalid : .refused, complain: complain)))
        } catch { return .failure(Failed(status: fail(error.localizedDescription, code: .invalid, complain: complain))) }
    }

    /// Says an answer: `value` as the document with `--json`, else `text`.
    public static func answer(_ text: @autoclosure () -> String, document value: some Encodable, say: (String) -> Void = { print($0) }) {
        say(json ? ((try? CommandOutput.document(value)) ?? "{}") : text())
    }

    /// Says what went wrong, as the error object with `--json`, and returns the status that goes with it.
    @discardableResult
    public static func fail(_ message: String, code: CommandOutput.Code, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        if json { FileHandle.standardError.write(Data((CommandOutput.error(message, code: code) + "\n").utf8)) } else { complain(message) }
        return code.status
    }

    /// The same for an error, coded by what it is: noodled not answering, or a refusal by what it says.
    @discardableResult
    public static func fail(_ error: Error, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        let message = error.localizedDescription
        let code: CommandOutput.Code = (error as? ServerControlError)?.notRunning == true ? .notRunning : .init(refusal: message)
        return fail(message, code: code, complain: complain)
    }

    public static func ask(_ question: String) -> Bool {
        print(question + " Type yes to go on: ", terminator: "")
        return readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
    }

    public static func complain(_ message: String) {
        FileHandle.standardError.write(Data("noodlectl: \(message)\n".utf8))
    }

    /// Rows aligned in columns, the last left as it is.
    static func table(_ rows: [[String]]) -> String {
        guard let count = rows.first?.count else { return "" }
        let widths = (0..<count).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            row.enumerated().map { column, text in column == count - 1 ? text : text.padding(toLength: widths[column], withPad: " ", startingAt: 0) }
                .joined(separator: "  ")
        }.joined(separator: "\n")
    }
}

/// The words after a noodlectl command, such as `user`: its verb, on its own the default, `list`, and its options.
struct AdminWords {
    struct Usage: Error {
        var message: String
        var code: Int32 = 64
        init(_ message: String, code: Int32 = 64) { self.message = message; self.code = code }
    }

    let verb: String
    private var words: [String]
    private let syntax: CommandSyntax?
    var shape: String { syntax?.shape ?? verb }

    init(_ arguments: [String], command: String, syntax: [CommandSyntax]) {
        var words = arguments
        verb = words.isEmpty || words[0].hasPrefix("--") ? "list" : words.removeFirst()
        self.words = words
        self.syntax = syntax.first { [verb] in $0.path == [command, verb] || $0.path == [command] }
    }

    mutating func flag(_ name: String) -> Bool {
        guard let index = words.firstIndex(of: name) else { return false }
        words.remove(at: index)
        return true
    }

    mutating func option(_ name: String) throws -> String? {
        guard let index = words.firstIndex(of: name) else { return nil }
        guard index + 1 < words.count else { throw Usage("\(name) needs a value.") }
        defer { words.removeSubrange(index...index + 1) }
        return words[index + 1]
    }

    /// Every value given with `name`, which may come more than once.
    mutating func options(_ name: String) throws -> [String] {
        var values: [String] = []
        while let value = try option(name) { values.append(value) }
        return values
    }

    /// What is left, when it matches the command and no options.
    func exactly() throws -> [String] {
        guard words.count == syntax?.arguments.count, !words.contains(where: { $0.hasPrefix("--") }) else { throw Usage("Use noodlectl \(shape).") }
        return words
    }

    func choice<Value>(_ word: String, _ choices: [String: Value]) throws -> Value {
        guard let value = choices[word] else { throw Usage("Use noodlectl \(shape).") }
        return value
    }
}
