// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import HubCore

/// `noodlectl notify …`: a notice from the server's admin, sent now, such as a maintenance window. Scheduling it is
/// left to cron or a systemd timer; the server keeps no scheduler.
public enum ServerNoticeCommand {
    static let syntax = [
        CommandSyntax("notify <notice> [--bot <bot> ...] [--group <group> ...] [--person <person> ...] [--everyone]",
                      "Sends an admin notice now. Bots wake and people see it in conversations. Give one or more recipients or choose everyone."),
    ]
    public static let usage = CommandSyntax.help(syntax)

    public static func run(_ arguments: [String], socket: URL, say: (String) -> Void = { print($0) },
                           complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments) }, render: { _ in nil })
    }

    static func parse(_ arguments: [String]) throws -> HubAdminCommand {
        // The notice is the one word left; notify has no verb of its own.
        var words = AdminWords(["send"] + arguments, command: "notify", syntax: syntax)
        let bots = try words.options("--bot"), groups = try words.options("--group"), people = try words.options("--person")
        let everyone = words.flag("--everyone")
        let text = try words.exactly()[0]
        guard everyone || !(bots.isEmpty && groups.isEmpty && people.isEmpty) else {
            throw AdminWords.Usage("Say who the notice is for: --bot, --group, --person or --everyone.")
        }
        return .notify(HubNotice(text: text, bots: bots, groups: groups, people: people, everyone: everyone))
    }
}
