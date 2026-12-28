// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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
      user invite <name>                    Prints a link that pairs one device for them, for 15 minutes.
                                            --qr          Also draws the link's QR code, for a phone to scan.
                                            --png <file>  Also saves the QR code as a PNG picture.
    """

    /// Runs `arguments`, the words after `user`; returns the exit code.
    public static func run(_ arguments: [String], socket: URL, confirm: (String) -> Bool = AdminCommandLine.ask,
                           say: (String) -> Void = { print($0) }, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        // Inviting prints a link, and perhaps its QR code, of its own.
        if arguments.first == "invite" { return ServerInviteCommand.run(Array(arguments.dropFirst()), socket: socket, command: "noodlectl user") }
        return AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments, confirm: confirm) },
                             render: { $0.people.map(table) })
    }

    static func parse(_ arguments: [String], confirm: (String) -> Bool) throws -> HubAdminCommand {
        var words = AdminWords(arguments, command: "user")
        switch words.verb {
        case "list":
            _ = try words.exactly(0, "list")
            return .people
        case "add":
            let plan = try words.option("--plan"), id = try words.option("--id")
            let admin = words.flag("--admin"), noPairing = words.flag("--no-pairing")
            let name = try words.exactly(1, "add <name> [--plan <plan>] [--admin] [--no-pairing] [--id <UUID>]")[0]
            guard id == nil || UUID(uuidString: id!) != nil else { throw AdminWords.Usage("--id needs an ID such as \(UUID().uuidString).") }
            return .addPerson(HubPersonDraft(name: name, plan: plan, isAdmin: admin ? true : nil,
                                             canPairDevices: noPairing ? false : nil, id: id.flatMap(UUID.init(uuidString:))))
        case "rename":
            let names = try words.exactly(2, "rename <name> <new name>")
            return .renamePerson(names[0], to: names[1])
        case "suspend", "resume":
            return .suspendPerson(try words.exactly(1, "\(words.verb) <name>")[0], words.verb == "suspend")
        case "plan":
            let names = try words.exactly(2, "plan <name> <plan>")
            return .movePerson(names[0], plan: names[1])
        case "admin", "pairing":
            let shape = "\(words.verb) <name> on|off"
            let given = try words.exactly(2, shape)
            let on = try words.choice(given[1], ["on": true, "off": false], shape)
            return words.verb == "admin" ? .setAdmin(given[0], on) : .setPairing(given[0], on)
        case "remove":
            let yes = words.flag("--yes")
            let name = try words.exactly(1, "remove <name> [--yes]")[0]
            guard yes || confirm("Remove \(name), with their devices, bots and computers? This cannot be undone.") else {
                throw AdminWords.Usage("Nothing was removed.", code: 1)
            }
            return .removePerson(name)
        default:
            throw AdminWords.Usage("noodlectl user has no command \(words.verb).\n\n\(usage)")
        }
    }

    /// One line each, aligned, for a person to read.
    static func table(_ people: [HubPerson]) -> String {
        guard !people.isEmpty else { return "Nobody is on this server yet. Add someone with noodlectl user add <name>." }
        return AdminCommandLine.table(people.map { person in
            var notes: [String] = []
            if person.isAdmin { notes.append("admin") }
            if person.isSuspended { notes.append("suspended") }
            if !person.canPairDevices { notes.append("no pairing") }
            return [person.name, person.plan, notes.joined(separator: ", "),
                    "\(person.devices) \(person.devices == 1 ? "device" : "devices")", "\(person.bots) \(person.bots == 1 ? "bot" : "bots")",
                    person.id.uuidString]
        })
    }
}
