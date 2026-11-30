import Foundation
import HubCore

/// `noodlectl user …`: the server's people, managed as Noodle Hub's Settings manage them, through the running
/// server's `HubAdministration`. People are named by name or ID, however the name is typed.
public enum ServerPeopleCommand {
    public static let usage = """
      user [list]                           Lists everyone: plan, admin, suspended, devices, bots and ID.
      user add <name>                       Adds someone. Safe to repeat: the same person with the same settings
                                            is left as they are.
                                            --plan <plan>  On this plan rather than Default.
                                            --admin        An admin, who manages the others from their devices.
                                            --no-pairing   Not pairing more of their own devices themselves.
                                            --id <UUID>    With this ID, as a scripted setup gives it each time.
      user rename <name> <new name>         Renames someone; their devices, bots, computers and usage stay theirs.
      user suspend <name>                   Stops their devices and bots until resumed, keeping everything.
      user resume <name>                    Lets them back in.
      user plan <name> <plan>               Moves them to another plan.
      user admin <name> on|off              Makes them an admin, or no longer one.
      user pairing <name> on|off            Lets them pair their own devices, or stops them.
      user remove <name> [--yes]            Removes them with their devices, bots and computers. Asks first.
    """

    /// Runs `arguments`, the words after `user`; returns the exit code.
    public static func run(_ arguments: [String], socket: URL, confirm: (String) -> Bool = ServerPeopleCommand.ask,
                           say: (String) -> Void = { print($0) }, complain: (String) -> Void = ServerPeopleCommand.complain) -> Int32 {
        let command: HubAdminCommand
        do { command = try parse(arguments, confirm: confirm) } catch let error as Usage {
            complain(error.message)
            return error.code
        } catch { complain(error.localizedDescription); return 64 }
        do {
            let answer = try ServerControl.admin(command, socket: socket)
            if let people = answer.people { say(table(people)) } else if let message = answer.message { say(message) }
            return 0
        } catch {
            complain(error.localizedDescription)
            return 1
        }
    }

    struct Usage: Error {
        var message: String
        var code: Int32 = 64
    }

    static func parse(_ arguments: [String], confirm: (String) -> Bool) throws -> HubAdminCommand {
        var words = arguments
        let verb = words.isEmpty ? "list" : words.removeFirst()
        func flag(_ name: String) -> Bool {
            guard let index = words.firstIndex(of: name) else { return false }
            words.remove(at: index)
            return true
        }
        func option(_ name: String) throws -> String? {
            guard let index = words.firstIndex(of: name) else { return nil }
            guard index + 1 < words.count else { throw Usage(message: "\(name) needs a value.") }
            defer { words.removeSubrange(index...index + 1) }
            return words[index + 1]
        }
        func exactly(_ count: Int, _ shape: String) throws -> [String] {
            guard words.count == count, !words.contains(where: { $0.hasPrefix("--") }) else { throw Usage(message: "Use noodlectl user \(shape).") }
            return words
        }
        func onOff(_ word: String, _ shape: String) throws -> Bool {
            switch word { case "on": return true; case "off": return false; default: throw Usage(message: "Use noodlectl user \(shape).") }
        }
        switch verb {
        case "list":
            _ = try exactly(0, "list")
            return .people
        case "add":
            let plan = try option("--plan"), id = try option("--id")
            let admin = flag("--admin"), noPairing = flag("--no-pairing")
            let name = try exactly(1, "add <name> [--plan <plan>] [--admin] [--no-pairing] [--id <UUID>]")[0]
            guard id == nil || UUID(uuidString: id!) != nil else { throw Usage(message: "--id needs an ID such as \(UUID().uuidString).") }
            return .addPerson(HubPersonDraft(name: name, plan: plan, isAdmin: admin ? true : nil,
                                             canPairDevices: noPairing ? false : nil, id: id.flatMap(UUID.init(uuidString:))))
        case "rename":
            let names = try exactly(2, "rename <name> <new name>")
            return .renamePerson(names[0], to: names[1])
        case "suspend", "resume":
            return .suspendPerson(try exactly(1, "\(verb) <name>")[0], verb == "suspend")
        case "plan":
            let names = try exactly(2, "plan <name> <plan>")
            return .movePerson(names[0], plan: names[1])
        case "admin", "pairing":
            let words = try exactly(2, "\(verb) <name> on|off")
            return verb == "admin" ? .setAdmin(words[0], try onOff(words[1], "admin <name> on|off"))
                                   : .setPairing(words[0], try onOff(words[1], "pairing <name> on|off"))
        case "remove":
            let yes = flag("--yes")
            let name = try exactly(1, "remove <name> [--yes]")[0]
            guard yes || confirm("Remove \(name), with their devices, bots and computers? This cannot be undone.") else {
                throw Usage(message: "Nothing was removed.", code: 1)
            }
            return .removePerson(name)
        default:
            throw Usage(message: "noodlectl user has no command \(verb).\n\n\(usage)")
        }
    }

    /// One line each, aligned, for a person to read.
    static func table(_ people: [HubPerson]) -> String {
        guard !people.isEmpty else { return "Nobody is on this server yet. Add someone with noodlectl user add <name>." }
        let rows = people.map { person -> [String] in
            var notes: [String] = []
            if person.isAdmin { notes.append("admin") }
            if person.isSuspended { notes.append("suspended") }
            if !person.canPairDevices { notes.append("no pairing") }
            return [person.name, person.plan, notes.joined(separator: ", "),
                    "\(person.devices) \(person.devices == 1 ? "device" : "devices")", "\(person.bots) \(person.bots == 1 ? "bot" : "bots")",
                    person.id.uuidString]
        }
        let widths = (0..<6).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            row.enumerated().map { column, text in column == 5 ? text : text.padding(toLength: widths[column], withPad: " ", startingAt: 0) }
                .joined(separator: "  ")
        }.joined(separator: "\n")
    }

    public static func ask(_ question: String) -> Bool {
        print(question + " Type yes to go on: ", terminator: "")
        return readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
    }

    public static func complain(_ message: String) {
        FileHandle.standardError.write(Data("noodlectl: \(message)\n".utf8))
    }
}
