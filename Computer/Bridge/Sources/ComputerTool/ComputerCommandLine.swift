// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import ComputerBridge
import NoodleExternalTools
import Foundation

/// The command line of Noodle Computer's client for people and agents: the Mac's noodle-computer and Linux's
/// ncomputer alike, with the same commands, help and MCP server. Each says only its name, its version, anything
/// to add to the help, and how it reaches its provider.
public enum ComputerCommandLine {
    /// Runs `arguments` and returns the exit code. `say` prints an answer, as text for people or with `--json` as one
    /// document; `complain` a mistake, with `--json` as the error object.
    public static func run(_ arguments: [String], name: String, version: String, help extra: String = "",
                           client: () throws -> ComputerClient,
                           say: (String) -> Void = { print($0) },
                           complain: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) async -> Int32 {
        var arguments = arguments
        let asJSON = CommandOutput.json(&arguments)
        func answer(_ object: [String: Any]) throws -> String {
            asJSON ? try CommandOutput.document(object) : ComputerAnswerText.text(object)
        }
        do {
            switch arguments.first {
            // `COMMAND --help` or `help COMMAND`: that command alone.
            case let command? where arguments.dropFirst().contains("--help") || (command == "help" && arguments.count > 1):
                let asked = command == "help" ? arguments[1] : command
                guard let usage = ComputerClient.usage(for: asked) else { throw ComputerBridgeError("Unknown command \(asked). Run \(name) help.") }
                say(usage.hasSuffix("\n") ? String(usage.dropLast()) : usage)
            case nil, "help", "--help", "-h":
                say(extra.isEmpty ? ComputerClient.usage : ComputerClient.usage + "\n" + extra)
            case "cp":
                guard arguments.count == 3 else { throw ComputerBridgeError("Use \(name) cp FROM TO, one of them COMPUTER:PATH.") }
                say(try answer(try await client().copy(try ComputerCopy(arguments[1], arguments[2]))))
            case "mcp":
                await MCPServer(name: name, version: version, instructions: ComputerClient.instructions,
                                source: ComputerMCPSource(client: try client())).run()
            default:
                let (operation, options) = try ComputerClient.parse(arguments)
                say(try answer(try await client().run(operation, options: options)))
            }
            return 0
        } catch {
            let message = error.localizedDescription
            let code: CommandOutput.Code = (error as? ComputerBridgeError)?.unavailable == true ? .notRunning : .init(refusal: message)
            complain(asJSON ? CommandOutput.error(message, code: code) : "\(name): \(message)")
            return code.status
        }
    }
}
