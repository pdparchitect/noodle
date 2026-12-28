// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore

/// `noodlectl export` and `noodlectl import`: someone's bots and groups, moved between machines in one export, as File ›
/// Export and Import move them in the apps.
public enum ServerTransferCommand {
    public static let usage = """
      export <folder> --person <name> [--yes]
                                            Packs the bots the server runs for them, with their groups, into one
                                            .noodleexport in the folder, and archives them here, so none runs in
                                            two places. noodled writes it, so its account must be able to. Asks
                                            first.
      import <export> --person <name>       Takes the bots and groups of a .noodleexport for them, each under its
                                            own ID.
                                            --harness <login>, --model, --effort  As for bot create, where their
                                            plan does not lend what its bots run on.
    """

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
        var words = AdminWords(["run"] + arguments.dropFirst(), command: verb)
        let person = try words.option("--person")
        switch verb {
        case "export":
            let yes = words.flag("--yes")
            let shape = "<folder> --person <name> [--yes]"
            let folder = try words.exactly(1, shape)[0]
            guard let person else { throw AdminWords.Usage("Say whose bots: use noodlectl export \(shape).") }
            guard yes || confirm("Export \(person)'s bots and groups, and archive them here?") else {
                throw AdminWords.Usage("Nothing was exported.", code: 1)
            }
            return .export(path: path(folder), person: person)
        default:
            let shape = "<export> --person <name> [--harness <login>] [--model <model>] [--effort <effort>]"
            let settings = HubBotSettings(harness: try words.option("--harness"), model: try words.option("--model"),
                                          effort: try words.option("--effort"))
            let bundle = try words.exactly(1, shape)[0]
            guard let person else { throw AdminWords.Usage("Say whose it is: use noodlectl import \(shape).") }
            return .importExport(path: path(bundle), person: person, settings)
        }
    }
}
