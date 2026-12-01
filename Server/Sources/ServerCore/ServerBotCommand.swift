import Foundation
import HubCore

/// `noodlectl bot …`: everyone's bots, managed as their owners manage them in the apps, through the running
/// server's `HubAdministration`. A bot is named by name or ID; `--person` says whose when several share a name.
public enum ServerBotCommand {
    public static let usage = """
      bot [list]                            Lists the bots people keep: owner, harness and model, access, heartbeat,
                                            state and ID.
                                            --person <name>  Only theirs.
                                            --archived       Archived bots too.
      bot heartbeat <bot> on|off            Wakes the bot to check on its work while idle, or not.
      bot access <bot> restricted|extended  Runs it in its sandbox, or with extended access where allowed. It
                                            starts again with the change.
      bot archive <bot>                     Archives it, keeping everything; unarchive brings it back.
      bot unarchive <bot>
      bot delete <bot> [--yes]              Deletes it with its workspace and conversations. Asks first.
                                            Each takes --person <name> for a bot whose name others' bots share.
    """

    /// Runs `arguments`, the words after `bot`; returns the exit code.
    public static func run(_ arguments: [String], socket: URL, confirm: (String) -> Bool = AdminCommandLine.ask,
                           say: (String) -> Void = { print($0) }, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments, confirm: confirm) },
                             render: { $0.bots.map(table) })
    }

    static func parse(_ arguments: [String], confirm: (String) -> Bool) throws -> HubAdminCommand {
        var words = AdminWords(arguments, command: "bot")
        let person = try words.option("--person")
        switch words.verb {
        case "list":
            let archived = words.flag("--archived")
            _ = try words.exactly(0, "list [--person <name>] [--archived]")
            return .bots(person: person, archived: archived)
        case "heartbeat":
            let shape = "heartbeat <bot> on|off"
            let given = try words.exactly(2, shape)
            return .setHeartbeat(bot: given[0], person: person, on: try words.choice(given[1], ["on": true, "off": false], shape))
        case "access":
            let shape = "access <bot> restricted|extended"
            let given = try words.exactly(2, shape)
            return .setAccess(bot: given[0], person: person,
                              extended: try words.choice(given[1], ["restricted": false, "extended": true], shape))
        case "archive", "unarchive":
            return .setArchived(bot: try words.exactly(1, "\(words.verb) <bot>")[0], person: person, archived: words.verb == "archive")
        case "delete":
            let yes = words.flag("--yes")
            let bot = try words.exactly(1, "delete <bot> [--yes]")[0]
            guard yes || confirm("Delete \(bot), with its workspace and conversations? This cannot be undone; archive keeps them.") else {
                throw AdminWords.Usage("Nothing was deleted.", code: 1)
            }
            return .deleteBot(bot: bot, person: person)
        default:
            throw AdminWords.Usage("noodlectl bot has no command \(words.verb).\n\n\(usage)")
        }
    }

    /// One line each, aligned, for a person to read.
    static func table(_ bots: [HubBotSummary]) -> String {
        guard !bots.isEmpty else { return "Nobody keeps a bot on this server yet." }
        return AdminCommandLine.table(bots.map { bot in
            [bot.name, bot.owner.map { "\($0)'s" } ?? "nobody's", [bot.harness, bot.model].compactMap { $0 }.joined(separator: " "),
             bot.access, bot.heartbeat ? "heartbeat on" : "heartbeat off", bot.archived ? "archived" : bot.state, bot.id.uuidString]
        })
    }
}
