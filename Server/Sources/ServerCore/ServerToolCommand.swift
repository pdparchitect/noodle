// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import HubCore

/// Tool administration is sent to the running Hub; this layer only reads terminal input and renders its answer.
public enum ServerToolCommand {
    private static let toolSettings = "[--url <https-url>] [--preset <preset>] [--field <key=value> ...] [--auth oauth|none|token|client]"
        + " [--header <name>] [--parameter <name>] [--scheme <word>]"
        + " [--token-url <https-url>] [--scope <text>] [--token-field <key=value> ...]"
        + " [--description <text>] [--instructions <text>]"
    static let syntax = [
        CommandSyntax("tool [list] [--person <person>]",
                      "Lists tool connections, their owner, authentication and credential status."),
        CommandSyntax("tool catalog",
                      "Lists the shared presets, sign-in requirements, runtime availability and fields."),
        CommandSyntax("tool create <name> --person <person> \(toolSettings)",
                      "Creates an unassigned connection using a preset or a URL. Custom MCP defaults to OAuth."),
        CommandSyntax("tool edit <tool> --person <person> [--name <name>] \(toolSettings)",
                      "Changes only the given settings. Name a connection by name or ID."),
        CommandSyntax("tool credentials <tool> --person <person> [--token-stdin] [--client-id <id>] [--secret-stdin] [--pair] [--input <file>]",
                      "Reads a token with echo off, a client secret with --client-id, or both values with --pair. Use --input for JSON from a file or - for standard input."),
        CommandSyntax("tool inspect <tool> --person <person>",
                      "Shows public configuration and assigned bot IDs, never credentials."),
        CommandSyntax("tool check <tool> --person <person>",
                      "Connects and lists the tools the service offers."),
        CommandSyntax("tool logout <tool> --person <person>",
                      "Forgets the connection's saved credentials on this server."),
        CommandSyntax("tool assign <tool> --person <person> --bot <bot>",
                      "Gives the bot access to the connection."),
        CommandSyntax("tool unassign <tool> --person <person> --bot <bot>",
                      "Removes the bot's access."),
        CommandSyntax("tool delete <tool> --person <person> [--yes]",
                      "Deletes the connection, saved credentials and bot assignments. Asks first."),
    ]
    public static let usage = CommandSyntax.help(syntax)

    public static func run(_ arguments: [String], socket: URL, confirm: (String) -> Bool = AdminCommandLine.ask,
                           say: (String) -> Void = { print($0) }, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        AdminCommandLine.run(socket: socket, say: say, complain: complain,
            parse: { try parse(arguments, confirm: confirm) }, render: { render($0, detailed: arguments.first == "inspect") })
    }

    static func parse(_ arguments: [String], confirm: (String) -> Bool = AdminCommandLine.ask,
                      input: () throws -> Data = { try ServerToolInput.read() },
                      prompt: (String) throws -> String = ServerToolInput.prompt) throws -> HubAdminCommand {
        var words = AdminWords(arguments, command: "tool", syntax: syntax)
        let person = try words.option("--person")
        if words.verb == "list" {
            _ = try words.exactly()
            return .tools(.list(person: person))
        }
        if words.verb == "catalog" {
            _ = try words.exactly()
            guard person == nil else { throw AdminWords.Usage("tool catalog lists the server's presets; leave out --person.") }
            return .tools(.catalog)
        }
        guard let person, !person.isEmpty else { throw AdminWords.Usage("tool \(words.verb) needs --person <name>.") }
        switch words.verb {
        case "create", "edit":
            var settings = HubToolSettings()
            settings.name = try words.option("--name")
            settings.endpoint = try address(words.option("--url"))
            settings.preset = try words.option("--preset")
            if let mode = try words.option("--auth") {
                let choices: [String: HubToolAuthentication] = ["none": .none, "token": .token, "client": .client, "oauth": .oauth]
                settings.authentication = try words.choice(mode, choices)
            }
            settings.tokenHeader = try words.option("--header")
            settings.tokenParameter = try words.option("--parameter")
            settings.tokenScheme = try words.option("--scheme")
            settings.tokenEndpoint = try address(words.option("--token-url"))
            settings.scope = try words.option("--scope")
            settings.description = try words.option("--description")
            settings.instructions = try words.option("--instructions")
            settings.fields = try pairs(words.options("--field"), option: "--field")
            settings.parameters = try pairs(words.options("--token-field"), option: "--token-field")
            let name = try words.exactly()[0]
            if words.verb == "create" {
                guard settings.name == nil else { throw AdminWords.Usage("Give the new tool's name once, after create.") }
                settings.name = name
                if settings.preset == nil, settings.authentication == nil { settings.authentication = .oauth }
                return .tools(.create(person: person, settings: settings))
            }
            return .tools(.edit(tool: name, person: person, settings: settings))
        case "credentials":
            let tokenStdin = words.flag("--token-stdin"), secretStdin = words.flag("--secret-stdin"), pair = words.flag("--pair")
            let clientID = try words.option("--client-id"), file = try words.option("--input")
            let name = try words.exactly()[0]
            guard !AdminCommandLine.json || file != nil || tokenStdin || (clientID != nil && secretStdin) else {
                throw AdminWords.Usage("With --json, supply credentials through --input, --token-stdin or --client-id with --secret-stdin.")
            }
            let secret: HubToolCredential
            if let file {
                guard !tokenStdin, !secretStdin, !pair, clientID == nil else { throw AdminWords.Usage("Use --input on its own for credential input.") }
                secret = try ServerToolInput.json(file == "-" ? input() : ServerToolInput.read(file))
            } else if pair {
                guard !tokenStdin, !secretStdin, clientID == nil else { throw AdminWords.Usage("Use --pair on its own, or --input for a piped pair.") }
                secret = .pair(first: try prompt("First value"), second: try prompt("Second value"))
            } else if let clientID {
                guard !tokenStdin else { throw AdminWords.Usage("Use --secret-stdin with --client-id.") }
                secret = .client(id: clientID, secret: try secretStdin ? ServerToolInput.line(input()) : prompt("Client secret"))
            } else {
                guard !secretStdin else { throw AdminWords.Usage("--secret-stdin needs --client-id.") }
                secret = .token(try tokenStdin ? ServerToolInput.line(input()) : prompt("Token"))
            }
            return .tools(.credentials(tool: name, person: person, secret: secret))
        case "inspect", "check", "logout":
            let name = try words.exactly()[0]
            switch words.verb {
            case "inspect": return .tools(.show(tool: name, person: person))
            case "check": return .tools(.check(tool: name, person: person))
            default: return .tools(.logout(tool: name, person: person))
            }
        case "assign", "unassign":
            guard let bot = try words.option("--bot") else { throw AdminWords.Usage("tool \(words.verb) needs --bot <bot>.") }
            let name = try words.exactly()[0]
            return .tools(.assign(tool: name, person: person, bot: bot, on: words.verb == "assign"))
        case "delete":
            let yes = words.flag("--yes"), name = try words.exactly()[0]
            if !yes {
                guard !AdminCommandLine.json else { throw AdminWords.Usage("Use --yes to delete a tool with --json.") }
                guard confirm("Delete \(name) for \(person), with its saved credentials and bot assignments?") else {
                    throw AdminWords.Usage("The tool connection was kept.", code: 1)
                }
            }
            return .tools(.delete(tool: name, person: person))
        case "login": throw AdminWords.Usage("Browser sign-in is not available through noodlectl. Use a connected Noodle app.")
        default: throw AdminWords.Usage("Use noodlectl tool list, catalog, create, edit, credentials, inspect, check, logout, assign, unassign or delete.")
        }
    }

    private static func address(_ value: String?) throws -> URL? {
        guard let value else { return nil }
        guard let address = URL(string: value) else { throw AdminWords.Usage("Enter a valid service URL.") }
        return address
    }
    private static func pairs(_ values: [String], option: String) throws -> [String: String]? {
        guard !values.isEmpty else { return nil }
        var fields: [String: String] = [:]
        for value in values {
            let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, fields[String(parts[0])] == nil else {
                throw AdminWords.Usage("\(option) needs unique key=value entries.")
            }
            fields[String(parts[0])] = String(parts[1])
        }
        return fields
    }
    static func render(_ answer: HubAdminAnswer, detailed: Bool) -> String? {
        if let presets = answer.toolPresets {
            return presets.isEmpty ? "No tool presets are available." : AdminCommandLine.table(
                [["PRESET", "TYPE", "SIGN-IN", "RUNTIME", "ID", "FIELDS"]] + presets.map {
                    [$0.name, $0.kind ?? "MCP", signIn($0.authentication),
                     $0.runtimeAvailable.map { $0 ? "Available" : "Adapter not loaded" } ?? "Unknown", $0.id, $0.fields.joined(separator: ", ")]
                })
        }
        if let functions = answer.functions {
            return functions.isEmpty ? "The connection offers no tools." : AdminCommandLine.table(
                [["TOOL", "DESCRIPTION"]] + functions.map { [$0.name, $0.description ?? ""] })
        }
        guard let tools = answer.tools else { return nil }
        if detailed {
            return tools.map { tool in
                var rows = [["Name", tool.name], ["ID", tool.id.uuidString], ["Owner", tool.person], ["URL", tool.endpoint.absoluteString],
                            ["Authentication", tool.authentication], ["Credentials", tool.credentialsStored ? "Stored" : "None"],
                            ["Bots", tool.botIDs.map(\.uuidString).joined(separator: ", ")]]
                for (title, value) in [("Header", tool.tokenHeader), ("Parameter", tool.tokenParameter), ("Scheme", tool.tokenScheme),
                                       ("Token URL", tool.tokenEndpoint?.absoluteString), ("Scope", tool.scope), ("Preset", tool.preset), ("Problem", tool.problem)] {
                    if let value { rows.append([title, value]) }
                }
                for (key, value) in (tool.fields ?? [:]).sorted(by: { $0.key < $1.key }) { rows.append([key, value]) }
                return AdminCommandLine.table(rows)
            }.joined(separator: "\n\n")
        }
        return tools.isEmpty ? "No tool connections." : AdminCommandLine.table([["TOOL", "OWNER", "AUTH", "CREDENTIALS", "ID"]]
            + tools.map { [$0.name, $0.person, $0.authentication, $0.credentialsStored ? "Stored" : "None", $0.id.uuidString] })
    }

    private static func signIn(_ kind: String?) -> String {
        switch kind {
        case "none": "None"
        case "token": "Token"
        case "client": "Client credentials"
        case "oauth": "Browser (app)"
        case "aws": "AWS (app)"
        default: "Unknown"
        }
    }
}
