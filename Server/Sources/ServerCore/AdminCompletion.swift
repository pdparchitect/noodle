// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import HubCore

extension AdminCommandLine {
    public static let commands: [CommandSyntax] = {
        var items = [
            CommandSyntax("check", "Checks the configuration and lists logins that need sign-in."),
            CommandSyntax("harness [list]", "Lists harnesses, profiles, sign-in status, plans and usage."),
            CommandSyntax("harness login <login> [--profile <profile>]", "Signs in to a login such as codex or claude-code/Work."),
        ]
        items += ServerPeopleCommand.syntax
        items += ServerBotCommand.syntax
        items += ServerTransferCommand.syntax
        items += ServerToolCommand.syntax
        items += ServerNoticeCommand.syntax
        items += ServerAlertsCommand.syntax
        items += ServerUsageCommand.syntax
        items += [
            CommandSyntax("computer [list]", "Lists computers lent to this server and whose each is."),
            CommandSyntax("computer lend <computer> --to <person>", "Lends a computer, by name or ID, to someone and their bots."),
            CommandSyntax("computer return <computer>", "Takes a computer back from someone and their bots."),
        ]
        return items
    }()

    #if !os(Windows)
    public static let completion = ShellCompletion("noodlectl", commands: commands, conflicts: [
        ["--follow", "--json"], ["--period", "--from"], ["--period", "--to"],
        ["--token-stdin", "--input", "--client-id", "--pair"], ["--token-stdin", "--input", "--secret-stdin", "--pair"],
        ["--url", "--preset"], ["--header", "--parameter"],
    ])

    /// Only read-only operations, even for a verb like delete or credentials. Never probe
    /// harness sign-ins or connect to a tool. The server resolves the owner and checks access.
    public static func names(_ value: String, _ context: ShellCompletion.Context) throws -> [String] {
        guard ["<person>", "<bot>", "<tool>", "<preset>", "<computer>", "<login>", "<profile>", "<plan>"].contains(value) else { return [] }
        let configuration = try ServerConfiguration(contentsOf: context.configuration ?? ServerConfiguration.defaultFile)
        let socket = configuration.socket
        switch value {
        case "<person>": return try ServerControl.admin(.people, socket: socket).people?.map(\.name) ?? []
        case "<bot>":
            let archived = context.path.last == "unarchive"
            let bots = try ServerControl.admin(.bots(person: context.person, archived: archived), socket: socket).bots ?? []
            return bots.filter { $0.archived == archived }.map(\.name)
        case "<tool>": return try ServerControl.admin(.tools(.list(person: context.person)), socket: socket).tools?.map(\.name) ?? []
        case "<preset>": return try ServerControl.admin(.tools(.catalog), socket: socket).toolPresets?.map(\.name) ?? []
        case "<computer>": return try ServerControl.computers(socket: socket).map(\.name)
        case "<plan>": return configuration.plans.map(\.name)
        case "<profile>": return configuration.profiles.values.flatMap { $0 }
        case "<login>":
            return configuration.harnesses.keys.flatMap { provider in
                [provider.rawValue] + (configuration.profiles[provider] ?? []).map { provider.rawValue + "/" + $0 }
            }
        default: return []
        }
    }
    #endif
}
