import ComputerBridge
import ComputerCore
import Foundation
import Glibc
import NComputerKit

let usage = """
USAGE: ncomputer <command> [--config <file>] [--socket <path>]

Uses the computers ncomputerd serves on this machine, as you. Name a computer by its name or its ID.

COMMANDS:
  list                     Lists the computers, with their state and ID.
  start <computer>         Starts a computer.
  stop <computer>          Stops a computer.
  cp <from> <to>           Copies a file between this machine and a computer, the computer's side written as
                           <computer>:<full path>, as Build box:/home/agent/.ssh/key or Windows:C:\\Users\\agent\\key.
                           Never replaces a file on either side. The computer starts if it is stopped.

OPTIONS:
  --config <file>  ncomputerd's file, which says where it answers (default: \(NComputerPlaces.current.configuration.path), if there is one).
  --socket <path>  Where ncomputerd answers, over its file.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ncomputer: \(message)\n".utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var file: URL?, givenSocket: URL?
var words: [String] = []
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--config":
        guard !arguments.isEmpty else { fail("--config needs a file.") }
        file = URL(fileURLWithPath: arguments.removeFirst())
    case "--socket":
        guard !arguments.isEmpty else { fail("--socket needs a path.") }
        givenSocket = URL(fileURLWithPath: arguments.removeFirst())
    case "--help", "-h": print(usage); exit(0)
    default:
        if argument.hasPrefix("--") { fail("ncomputer has no option \(argument).\n\n\(usage)") }
        words.append(argument)
    }
}
guard let command = words.first else { print(usage); exit(0) }

let socket: URL
do { socket = try givenSocket ?? NComputerConfiguration.load(file, places: .current).socket } catch { fail(error.localizedDescription) }

/// Only the account that made the socket answers: ncomputerd's own, as nobody else can write where it serves.
let provider: uid_t = {
    var info = stat()
    guard lstat(socket.path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else {
        fail("ncomputerd is not answering at \(socket.path). Is it running?")
    }
    return info.st_uid
}()

/// A folder of the person's own where files wait on their way, which only they can open.
let client = ComputerClient(staging: {
    let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/run/user/\(getuid())"
    let root = FileManager.default.fileExists(atPath: runtime)
        ? URL(fileURLWithPath: runtime).appendingPathComponent("ncomputer", isDirectory: true)
        : FileManager.default.temporaryDirectory.appendingPathComponent("ncomputer-\(getuid())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return root
}, call: { request, staging in
    try await ComputerConnection.call(request, socket: socket, staging: staging) { try ComputerConnection.authenticatePeer($0, users: [provider]) }
})

@MainActor func run() async throws {
    switch command {
    case "list":
        let all = try await client.computers()
        if all.isEmpty { print("No computers yet.") }
        for computer in all { print("\(computer.name)\t\(computer.kind)\t\(computer.state)\t\(computer.id.uuidString)") }
    case "start", "stop":
        guard words.count == 2 else { throw ComputerError("Use ncomputer \(command) <computer>.") }
        let target = try await client.computer(words[1])
        if command == "start" { try await client.start(target) } else { try await client.stop(target) }
        print("\(target.name): \(command == "start" ? "running" : "stopped").")
    case "cp":
        guard words.count == 3 else { throw ComputerError("Use ncomputer cp <from> <to>, one of them <computer>:<full path>.") }
        let copy = try ComputerCopy(words[1], words[2])
        let done = try await client.copy(copy)
        print(copy.direction == .up ? "Copied \(done.bytes) bytes to \(done.computer.name):\(copy.path)."
                                    : "Copied \(done.bytes) bytes from \(done.computer.name):\(copy.path) to \(done.local.path).")
    default:
        throw ComputerError("ncomputer has no command \(command).\n\n\(usage)")
    }
}

let done = DispatchSemaphore(value: 0)
Task { @MainActor in
    do { try await run() } catch { fail(error.localizedDescription) }
    done.signal()
}
while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
