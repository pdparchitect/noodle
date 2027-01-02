// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import HubCore

/// `noodlectl user …`: the server's people, managed as Noodle Hub's Settings manage them, through the running
/// server's `HubAdministration`. People are named by name or ID, however the name is typed.
public enum ServerPeopleCommand {
    static let syntax = [
        CommandSyntax("user [list]",
                      "Lists everyone, their plan, permissions, suspension, devices, bots and ID."),
        CommandSyntax("user add <name> [--plan <plan>] [--admin] [--no-pairing] [--id <UUID>]",
                      "Adds someone on the chosen plan or Default. Safe to repeat with the same settings. --no-pairing prevents them pairing more devices."),
        CommandSyntax("user rename <person> <new-name>",
                      "Renames someone, keeping their devices, bots, computers and usage."),
        CommandSyntax("user suspend <person>",
                      "Stops their devices and bots until resumed."),
        CommandSyntax("user resume <person>",
                      "Lets them back in."),
        CommandSyntax("user plan <person> <plan> [--yes]",
                      "Moves them to another plan."),
        CommandSyntax("user admin <person> on|off",
                      "Gives or removes permission to manage other people."),
        CommandSyntax("user pairing <person> on|off",
                      "Lets them pair their own devices or stops them."),
        CommandSyntax("user remove <person> [--yes]",
                      "Removes them with their devices, bots and computers. Asks first."),
        CommandSyntax("user invite <person> [--qr] [--png <file>]",
                      "Prints a link that pairs one device for 15 minutes. --qr draws a QR code. --png saves it as a PNG."),
    ]
    public static let usage = CommandSyntax.help(syntax)

    /// Runs `arguments`, the words after `user`; returns the exit code.
    public static func run(_ arguments: [String], socket: URL, confirm: (String) -> Bool = AdminCommandLine.ask,
                           say: (String) -> Void = { print($0) }, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        // Inviting prints a link, and perhaps its QR code, of its own.
        if arguments.first == "invite" { return ServerInviteCommand.run(Array(arguments.dropFirst()), socket: socket, command: "noodlectl user") }
        return AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments, confirm: confirm) },
                                    before: { command in
            if case .movePerson(let person, let plan) = command, !arguments.contains("--yes") { try stopping(person, on: plan, socket: socket, confirm: confirm) }
        }, render: { $0.people.map(table) })
    }

    /// Says which bots would stop on the plan and asks first; asks nothing when none would.
    private static func stopping(_ person: String, on plan: String, socket: URL, confirm: (String) -> Bool) throws {
        guard let message = try ServerControl.admin(.botsStopping(person, plan: plan), socket: socket).message else { return }
        guard confirm("\(message) Move them?") else { throw AdminWords.Usage("Nothing was changed.", code: 1) }
    }

    static func parse(_ arguments: [String], confirm: (String) -> Bool) throws -> HubAdminCommand {
        var words = AdminWords(arguments, command: "user", syntax: syntax)
        switch words.verb {
        case "list":
            _ = try words.exactly()
            return .people
        case "add":
            let plan = try words.option("--plan"), id = try words.option("--id")
            let admin = words.flag("--admin"), noPairing = words.flag("--no-pairing")
            let name = try words.exactly()[0]
            guard id == nil || UUID(uuidString: id!) != nil else { throw AdminWords.Usage("--id needs an ID such as \(UUID().uuidString).") }
            return .addPerson(HubPersonDraft(name: name, plan: plan, isAdmin: admin ? true : nil,
                                             canPairDevices: noPairing ? false : nil, id: id.flatMap(UUID.init(uuidString:))))
        case "rename":
            let names = try words.exactly()
            return .renamePerson(names[0], to: names[1])
        case "suspend", "resume":
            return .suspendPerson(try words.exactly()[0], words.verb == "suspend")
        case "plan":
            _ = words.flag("--yes")
            let names = try words.exactly()
            return .movePerson(names[0], plan: names[1])
        case "admin", "pairing":
            let given = try words.exactly()
            let on = try words.choice(given[1], ["on": true, "off": false])
            return words.verb == "admin" ? .setAdmin(given[0], on) : .setPairing(given[0], on)
        case "remove":
            let yes = words.flag("--yes")
            let name = try words.exactly()[0]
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
