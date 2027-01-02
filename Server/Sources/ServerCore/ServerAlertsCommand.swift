// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import HubCore

/// `noodlectl alerts …`: whether phones that are away hear of replies through Noodle Push. The running server takes it at
/// once and keeps it, so no bot is stopped for it.
public enum ServerAlertsCommand {
    static let syntax = [
        CommandSyntax("alerts [on|off]", "Alerts sleeping phones through Noodle Push when a reply or question waits, or says whether it does."),
    ]
    public static let usage = CommandSyntax.help(syntax)

    public static func run(_ arguments: [String], socket: URL, say: (String) -> Void = { print($0) },
                           complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments) }, render: { _ in nil })
    }

    static func parse(_ arguments: [String]) throws -> HubAdminCommand {
        switch arguments {
        case []: .alerts(nil)
        case ["on"]: .alerts(true)
        case ["off"]: .alerts(false)
        default: throw AdminWords.Usage("Use noodlectl alerts, alerts on or alerts off.")
        }
    }
}
