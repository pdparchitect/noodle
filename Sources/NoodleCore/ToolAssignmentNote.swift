import BrowserBridge
import ComputerBridge
import Foundation

/// What a bot is told when someone gives it computers or browsers, or takes them away. Its instructions change with
/// them, but a bot between turns would not know to look, nor that what it was waiting for has come; every host, the
/// Mac and each Hub, wakes it with this.
public enum ToolAssignmentNote {
    /// Nil when the bot has the same computers as before.
    public static func computers(before: [RemoteComputer], after: [RemoteComputer]) -> String? {
        note(given: after.filter { computer in !before.contains { $0.id == computer.id } }.map { "\($0.name) (\($0.kind))" },
             taken: before.filter { computer in !after.contains { $0.id == computer.id } }.map(\.name),
             one: "computer", many: "computers", skill: "computer")
    }

    /// Nil when the bot has the same browsers as before.
    public static func browsers(before: [RemoteBrowser], after: [RemoteBrowser]) -> String? {
        note(given: after.filter { browser in !before.contains { $0.id == browser.id } }.map(\.name),
             taken: before.filter { browser in !after.contains { $0.id == browser.id } }.map(\.name),
             one: "browser", many: "browsers", skill: "browser")
    }

    private static func note(given: [String], taken: [String], one: String, many: String, skill: String) -> String? {
        guard !given.isEmpty || !taken.isEmpty else { return nil }
        var sentences: [String] = []
        if !given.isEmpty {
            sentences.append("You were given the \(given.count == 1 ? one : many) \(list(given)). "
                             + "Read .agents/skills/\(skill)/SKILL.md for how to use \(given.count == 1 ? "it" : "them").")
        }
        if !taken.isEmpty {
            sentences.append("You no longer have the \(taken.count == 1 ? one : many) \(list(taken)); stop using \(taken.count == 1 ? "it" : "them").")
        }
        sentences.append("If you were waiting for this, carry on with that work. Otherwise finish silently.")
        return sentences.joined(separator: " ")
    }

    private static func list(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}
