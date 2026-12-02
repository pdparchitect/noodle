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
      bot create <name> --person <name> --harness <login>
                                            Makes a bot for them, on a login their plan lends, written as in the
                                            file: codex, or codex/Work.
                                            --model <model>       Rather than the login's default.
                                            --effort <effort>     How hard its model thinks.
                                            --description <text>  What it is for.
      bot edit <bot>                        Changes what is given and keeps the rest; it starts again with it.
                                            --name <name>, --harness <login>, and the options of create.
      bot transfer <bot> <person> [--yes]   Gives it to them, with its workspace and its owner's conversations
                                            with it. It leaves its old owner's groups and shares, and the
                                            connections and computers they lent it. Asks first.
                                            --harness <login>, --model, --effort  As for create, where their
                                            plan does not lend what it runs on.
      bot import <bundle> --person <name>   Takes a bot packed on a Mac (a .noodlebot) for them, under its own ID.
                                            --harness <login>, --model, --effort  As for create, where their
                                            plan does not lend what it runs on.
      bot log <bot> [--follow]              What it has been doing since the server started, as Show Activity
                                            shows it: each line with its time, and its output under it.
                                            --follow  Keeps saying what it does, until Control-C.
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
        if arguments.first == "log", arguments.contains("--follow") { return follow(arguments, socket: socket, complain: complain) }
        return AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments, confirm: confirm) },
                                    render: render)
    }

    private static func render(_ answer: HubAdminAnswer) -> String? {
        if let activity = answer.activity, !activity.isEmpty {
            var follower = Follower()
            return follower.next(activity).trimmingCharacters(in: .newlines)
        }
        return answer.message == nil ? answer.bots.map(table) : nil
    }

    /// Asks for the bot's activity every second and says what is new, until stopped.
    static func follow(_ arguments: [String], socket: URL, complain: (String) -> Void,
                       pause: () -> Bool = { Thread.sleep(forTimeInterval: 1); return true },
                       write: (String) -> Void = { FileHandle.standardOutput.write(Data($0.utf8)) }) -> Int32 {
        let command: HubAdminCommand
        switch AdminCommandLine.parsed({ try parse(arguments, confirm: { _ in false }) }, complain: complain) {
        case .success(let parsed): command = parsed
        case .failure(let failure): return failure.status
        }
        var follower = Follower()
        repeat {
            do { write(follower.next(try ServerControl.admin(command, socket: socket).activity ?? [])) } catch {
                return AdminCommandLine.fail(error, complain: complain)
            }
        } while pause()
        return 0
    }

    /// What is new in a bot's activity since the last look: a line not said yet, and what a line said already gained
    /// as its output streamed in. A line that changed otherwise is said again.
    struct Follower {
        private let time: (Date) -> String
        private var said: [UUID: String] = [:]
        private var atLineStart = true

        init(time: @escaping (Date) -> String = { $0.formatted(.dateTime.hour().minute().second()) }) { self.time = time }

        mutating func next(_ lines: [HubActivityLine]) -> String {
            var text = ""
            func add(_ part: String) {
                guard !part.isEmpty else { return }
                text += part
                atLineStart = part.hasSuffix("\n")
            }
            for line in lines where said[line.id] != line.detail {
                if let before = said[line.id], line.detail.hasPrefix(before) {
                    add(String(line.detail.dropFirst(before.count)))
                } else {
                    if !atLineStart { add("\n") }
                    add("[\(time(line.date))] \(line.title)\n" + line.detail)
                }
                said[line.id] = line.detail
            }
            // The log keeps only its latest lines.
            let kept = Set(lines.map(\.id))
            said = said.filter { kept.contains($0.key) }
            return text
        }
    }

    static func parse(_ arguments: [String], confirm: (String) -> Bool) throws -> HubAdminCommand {
        var words = AdminWords(arguments, command: "bot")
        let person = try words.option("--person")
        switch words.verb {
        case "list":
            let archived = words.flag("--archived")
            _ = try words.exactly(0, "list [--person <name>] [--archived]")
            return .bots(person: person, archived: archived)
        case "create":
            let shape = "create <name> --person <name> --harness <login> [--model <model>] [--effort <effort>] [--description <text>]"
            var settings = try self.settings(&words)
            guard let person, settings.harness != nil, settings.name == nil else { throw AdminWords.Usage("Use noodlectl bot \(shape).") }
            settings.name = try words.exactly(1, shape)[0]
            return .createBot(person: person, settings)
        case "edit":
            let shape = "edit <bot> [--name <name>] [--harness <login>] [--model <model>] [--effort <effort>] [--description <text>]"
            let settings = try self.settings(&words)
            let bot = try words.exactly(1, shape)[0]
            guard !settings.isEmpty else { throw AdminWords.Usage("Say what to change: use noodlectl bot \(shape).") }
            return .editBot(bot: bot, person: person, settings)
        case "transfer":
            let yes = words.flag("--yes")
            let settings = try self.settings(&words)
            let given = try words.exactly(2, "transfer <bot> <person> [--harness <login>] [--model <model>] [--effort <effort>] [--yes]")
            guard settings.name == nil, settings.description == nil else {
                throw AdminWords.Usage("noodlectl bot transfer takes --harness, --model and --effort; change the rest with bot edit.")
            }
            guard yes || confirm("Give \(given[0]) to \(given[1]), with its workspace and its owner's conversations with it? "
                                 + "Its owner no longer has it.") else {
                throw AdminWords.Usage("Nothing was given.", code: 1)
            }
            return .transferBot(bot: given[0], person: person, to: given[1], settings)
        case "import":
            let shape = "import <bundle> --person <name> [--harness <login>] [--model <model>] [--effort <effort>]"
            let settings = try self.settings(&words)
            let path = try words.exactly(1, shape)[0]
            guard let person else { throw AdminWords.Usage("Say whose it is: use noodlectl bot \(shape).") }
            guard settings.name == nil, settings.description == nil else {
                throw AdminWords.Usage("noodlectl bot import takes --harness, --model and --effort; change the rest with bot edit.")
            }
            // noodled reads the bundle; it may run from another folder.
            return .importBot(path: URL(fileURLWithPath: path).standardizedFileURL.path, person: person, settings)
        case "log":
            let follow = words.flag("--follow")
            let bot = try words.exactly(1, "log <bot> [--follow]")[0]
            if follow, AdminCommandLine.json {
                throw AdminWords.Usage("noodlectl bot log --follow says lines as they come; leave out --json.")
            }
            return .botLog(bot: bot, person: person, folded: !follow)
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

    private static func settings(_ words: inout AdminWords) throws -> HubBotSettings {
        HubBotSettings(name: try words.option("--name"), harness: try words.option("--harness"), model: try words.option("--model"),
                       effort: try words.option("--effort"), description: try words.option("--description"))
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
