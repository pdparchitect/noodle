import ComputerBridge
import ComputerTool
import Foundation
import Glibc
import NComputerKit
import NoodleExternalTools

/// ncomputer: Noodle Computer's computers for people and agents on this machine, as commands and as an MCP server. It
/// is the Mac's noodle-computer, the same client (ComputerTool's ComputerClient), reaching ncomputerd's socket as the
/// account it runs as instead of the Mac app's.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ncomputer: \(message)\n".utf8))
    exit(1)
}

// Where ncomputerd answers: its file's socket, or --socket; the rest is the client's.
var arguments = Array(CommandLine.arguments.dropFirst())
var file: URL?, givenSocket: URL?
for option in ["--config", "--socket"] {
    while let index = arguments.firstIndex(of: option) {
        guard index + 1 < arguments.count else { fail("\(option) needs a value.") }
        let value = URL(fileURLWithPath: arguments[index + 1])
        if option == "--config" { file = value } else { givenSocket = value }
        arguments.removeSubrange(index...(index + 1))
    }
}

func client() throws -> ComputerClient {
    let socket = try givenSocket ?? NComputerConfiguration.load(file, places: .current).socket
    // Only the account that made the socket answers: ncomputerd's, as nobody else can write where it serves.
    var info = stat()
    guard lstat(socket.path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else {
        throw ComputerBridgeError("ncomputerd is not answering at \(socket.path). Is it running?")
    }
    let provider = info.st_uid
    // Files wait on their way in a folder of the person's own, which only they can open.
    let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/run/user/\(getuid())"
    let root = FileManager.default.fileExists(atPath: runtime)
        ? URL(fileURLWithPath: runtime).appendingPathComponent("ncomputer", isDirectory: true)
        : FileManager.default.temporaryDirectory.appendingPathComponent("ncomputer-\(getuid())", isDirectory: true)
    return ComputerClient(environment: ProcessInfo.processInfo.environment,
                          directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                          stagingRoot: {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }) { request in
        try await ComputerConnection.call(request, socket: socket, staging: root) { try ComputerConnection.authenticatePeer($0, users: [provider]) }
    }
}

func printJSON(_ object: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: data, as: UTF8.self))
}

switch arguments.first {
// `COMMAND --help` or `help COMMAND`: that command alone.
case let name? where arguments.dropFirst().contains("--help") || (name == "help" && arguments.count > 1):
    let command = name == "help" ? arguments[1] : name
    guard let usage = ComputerClient.usage(for: command) else { fail("Unknown command \(command). Run ncomputer help.") }
    print(usage, terminator: "")
case nil, "help", "--help", "-h":
    print(ComputerClient.usage + "\nOptions for every command: --config FILE (ncomputerd's file), --socket PATH (where it answers).")
case "cp":
    do {
        guard arguments.count == 3 else { throw ComputerBridgeError("Use ncomputer cp FROM TO, one of them COMPUTER:PATH.") }
        try printJSON(try await client().copy(try ComputerCopy(arguments[1], arguments[2])))
    } catch { fail(error.localizedDescription) }
case "mcp":
    do {
        await MCPServer(name: "ncomputer", version: "0", instructions: ComputerClient.instructions,
                        source: ComputerMCPSource(client: try client())).run()
    } catch { fail(error.localizedDescription) }
default:
    do {
        let (operation, options) = try ComputerClient.parse(arguments)
        try printJSON(try await client().run(operation, options: options))
    } catch { fail(error.localizedDescription) }
}
