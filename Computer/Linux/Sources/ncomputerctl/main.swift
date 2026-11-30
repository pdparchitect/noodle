import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import Glibc
import NComputerKit

let usage = """
USAGE: ncomputerctl <command> [--data <folder>] [--socket <path>]

Adds, lists, updates and removes the computers ncomputerd serves; ncomputerd sees each change at once. Run it as the
account ncomputerd runs as: yourself for your own user service, or as with sudo -u ncomputerd ncomputerctl list.

COMMANDS:
  add <name> <user@host[:port]>  Adds a computer reached over SSH, once it signs in, trusting the key it answers with.
                                 --key <file>  Signs in with this private key, as ssh-keygen writes it.
                                 --password    Signs in with a password, asked for here.
                                 Neither, for a server that lets the account in as it is.
  list                           Lists the computers, with who each is kept for and whether a newer image is out.
  update <name>                  Moves a Linux computer to its image's newest version, keeping people's files. It
                                 stops meanwhile and runs again after, if it ran.
  remove <name>                  Removes a computer and its sign-in.

OPTIONS:
  --data <folder>  Where ncomputerd keeps its computers (default: \(NComputerPlaces.current.data.path)).
  --socket <path>  Where ncomputerd answers, for update (default: \(NComputerPlaces.current.socket.path)).
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ncomputerctl: \(message)\n".utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var data = NComputerPlaces.current.data
var socket = NComputerPlaces.current.socket
var key: String?
var password = false
var words: [String] = []
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--data":
        guard !arguments.isEmpty else { fail("--data needs a folder.") }
        data = URL(fileURLWithPath: arguments.removeFirst())
    case "--socket":
        guard !arguments.isEmpty else { fail("--socket needs a path.") }
        socket = URL(fileURLWithPath: arguments.removeFirst())
    case "--key":
        guard !arguments.isEmpty else { fail("--key needs a file.") }
        key = arguments.removeFirst()
    case "--password": password = true
    case "--help", "-h": print(usage); exit(0)
    default:
        if argument.hasPrefix("--") { fail("ncomputerctl has no option \(argument).\n\n\(usage)") }
        words.append(argument)
    }
}
guard let command = words.first else { print(usage); exit(0) }

guard access(data.path, W_OK) == 0 || (errno == ENOENT && access(data.deletingLastPathComponent().path, W_OK) == 0) else {
    fail("cannot change \(data.path). Run ncomputerctl as ncomputerd's account, as with sudo -u ncomputerd ncomputerctl \(command).")
}

func secret() throws -> SSHSecret? {
    if let key {
        guard let text = try? String(contentsOfFile: key, encoding: .utf8) else { throw ComputerError("Cannot read \(key).") }
        return .key(try SSHKey(text: text))
    }
    if password {
        guard let typed = getpass("Password: ") else { throw ComputerError("No password was given.") }
        return .password(String(cString: typed))
    }
    return nil
}

@MainActor func run() async throws {
    let computers = try LinuxComputers(data: data)
    switch command {
    case "add":
        guard words.count == 3 else { throw ComputerError("Use ncomputerctl add <name> <user@host[:port]>.") }
        let added = try await computers.addSSH(name: words[1], address: words[2], secret: try secret())
        print("Added \(added.name), \(added.ssh?.address ?? "").")
    case "list":
        let all = try computers.library.load()
        if all.isEmpty { print("No computers yet. Add one with ncomputerctl add.") }
        for computer in all {
            let owner = computer.hubOwner.map { ", kept for \($0.name)" } ?? ""
            let update = computers.imageUpdateAvailable(computer.id) ? ", newer image out: ncomputerctl update \(computer.name)" : ""
            print("\(computer.name)\t\(computer.ssh?.address ?? computer.kind.title)\(owner)\(update)")
        }
    case "update":
        guard words.count == 2 else { throw ComputerError("Use ncomputerctl update <name>.") }
        guard let computer = try computers.library.load().first(where: { $0.name.caseInsensitiveCompare(words[1]) == .orderedSame }) else {
            throw ComputerError("There is no computer named \(words[1]).")
        }
        // ncomputerd does it, as it knows whether the computer runs; this says how it goes meanwhile.
        let authenticate: @Sendable (Int32) throws -> String = { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }
        let socket = socket
        let watch = Task {
            var said = ""
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let listed = try? await ComputerConnection.call(ComputerRequest(.list), socket: socket, authenticate: authenticate)
                guard let state = listed?.computers?.first(where: { $0.id == computer.id })?.state,
                      state != said, !["Running", "Stopped"].contains(state) else { continue }
                said = state
                print(state)
            }
        }
        defer { watch.cancel() }
        print("Updating \(computer.name)…")
        let answer = try await ComputerConnection.call(ComputerRequest(.updateImage, computerID: computer.id), socket: socket,
                                                      authenticate: authenticate)
        print(answer.message ?? "Done.")
    case "remove":
        guard words.count == 2 else { throw ComputerError("Use ncomputerctl remove <name>.") }
        try await computers.remove(named: words[1])
        print("Removed \(words[1]).")
    default:
        throw ComputerError("ncomputerctl has no command \(command).\n\n\(usage)")
    }
}

let done = DispatchSemaphore(value: 0)
Task { @MainActor in
    do { try await run() } catch { fail(error.localizedDescription) }
    done.signal()
}
// The work runs on the main actor; the main thread serves it until it is done.
while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
