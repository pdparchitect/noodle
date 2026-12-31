// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import HubCore

/// `noodlectl export` and `noodlectl import`: someone's bots and groups, moved between machines in one export, as File ›
/// Export and Import move them in the apps.
public enum ServerTransferCommand {
    static let syntax = [
        CommandSyntax("export <folder> --person <person> [--yes]",
                      "Packs their bots and groups into one .noodleexport in a folder writable by noodled. Archives them here so none runs in two places. Asks first."),
        CommandSyntax("import <file> --person <person> \(ServerBotCommand.loginOptions)",
                      "Imports the bots and groups from a .noodleexport, keeping their IDs. Choose a login if their plan does not lend the original one."),
    ]
    public static let usage = CommandSyntax.help(syntax)

    /// Runs `arguments`, from `export` or `import` on; returns the exit code.
    public static func run(_ arguments: [String], socket: URL, confirm: (String) -> Bool = AdminCommandLine.ask,
                           say: (String) -> Void = { print($0) }, complain: (String) -> Void = AdminCommandLine.complain) -> Int32 {
        AdminCommandLine.run(socket: socket, say: say, complain: complain, parse: { try parse(arguments, confirm: confirm) },
                             render: { _ in nil })
    }

    static func parse(_ arguments: [String], confirm: (String) -> Bool) throws -> HubAdminCommand {
        let verb = arguments.first ?? ""
        // noodled reads and writes the path; it may run from another folder.
        func path(_ typed: String) -> String { URL(fileURLWithPath: typed).standardizedFileURL.path }
        var words = AdminWords(["run"] + arguments.dropFirst(), command: verb, syntax: syntax)
        let person = try words.option("--person")
        switch verb {
        case "export":
            let yes = words.flag("--yes")

            let folder = try words.exactly()[0]
            guard let person else { throw AdminWords.Usage("Say whose bots: use noodlectl \(words.shape).") }
            guard yes || confirm("Export \(person)'s bots and groups, and archive them here?") else {
                throw AdminWords.Usage("Nothing was exported.", code: 1)
            }
            return .export(path: path(folder), person: person)
        default:

            let settings = HubBotSettings(harness: try words.option("--harness"), model: try words.option("--model"),
                                          effort: try words.option("--effort"))
            let bundle = try words.exactly()[0]
            guard let person else { throw AdminWords.Usage("Say whose it is: use noodlectl \(words.shape).") }
            return .importExport(path: path(bundle), person: person, settings)
        }
    }
}
