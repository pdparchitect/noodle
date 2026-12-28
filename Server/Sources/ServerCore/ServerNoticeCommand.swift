// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore

/// `noodlectl notify …`: a notice from the server's admin, sent now, such as a maintenance window. Scheduling it is
/// left to cron or a systemd timer; the server keeps no scheduler.
public enum ServerNoticeCommand {
    public static let usage = """
      notify "<notice>"                     Tells bots and people something from you, now. Bots are woken with it
                                            as the admin's notice, not a request; people see it in their
                                            conversations. Say who, each more than once if need be:
                                            --bot <bot>       A bot.
                                            --group <group>   A group: its people and its bots.
                                            --person <name>   Someone's bots, and them in their conversations.
                                            --everyone        Every bot and everyone.
    """

    public static func run(_ arguments: [String], socket: URL, say: (String) -> Void = { print($0) },
                           complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments) }, render: { _ in nil })
    }

    static func parse(_ arguments: [String]) throws -> HubAdminCommand {
        // The notice is the one word left; notify has no verb of its own.
        var words = AdminWords(["send"] + arguments, command: "notify")
        let bots = try words.options("--bot"), groups = try words.options("--group"), people = try words.options("--person")
        let everyone = words.flag("--everyone")
        let shape = #"[--bot <bot>] [--group <group>] [--person <name>] [--everyone] "<notice>""#
        let text = try words.exactly(1, shape)[0]
        guard everyone || !(bots.isEmpty && groups.isEmpty && people.isEmpty) else {
            throw AdminWords.Usage("Say who the notice is for: --bot, --group, --person or --everyone.")
        }
        return .notify(HubNotice(text: text, bots: bots, groups: groups, people: people, everyone: everyone))
    }
}
