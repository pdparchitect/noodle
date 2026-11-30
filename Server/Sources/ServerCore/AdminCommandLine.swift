import Foundation
import HubCore

/// What noodlectl's admin commands share: their words read one way, sent to the running server as one of
/// `HubAdministration`'s commands, and its answer said back.
public enum AdminCommandLine {
    /// Sends what `parse` makes of the words; `render` says a list, or else the answer's sentence is said.
    static func run(socket: URL, say: (String) -> Void, complain: (String) -> Void,
                    parse: () throws -> HubAdminCommand, render: (HubAdminAnswer) -> String?) -> Int32 {
        let command: HubAdminCommand
        do { command = try parse() } catch let usage as AdminWords.Usage {
            complain(usage.message)
            return usage.code
        } catch { complain(error.localizedDescription); return 64 }
        do {
            let answer = try ServerControl.admin(command, socket: socket)
            if let text = render(answer) ?? answer.message { say(text) }
            return 0
        } catch {
            complain(error.localizedDescription)
            return 1
        }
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
    private let command: String

    init(_ arguments: [String], command: String) {
        var words = arguments
        verb = words.isEmpty || words[0].hasPrefix("--") ? "list" : words.removeFirst()
        self.words = words
        self.command = command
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

    /// What is left, when it is exactly `count` words and no options.
    func exactly(_ count: Int, _ shape: String) throws -> [String] {
        guard words.count == count, !words.contains(where: { $0.hasPrefix("--") }) else { throw Usage("Use noodlectl \(command) \(shape).") }
        return words
    }

    func choice<Value>(_ word: String, _ choices: [String: Value], _ shape: String) throws -> Value {
        guard let value = choices[word] else { throw Usage("Use noodlectl \(command) \(shape).") }
        return value
    }
}
