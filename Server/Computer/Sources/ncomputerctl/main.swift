// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import CommandOutput
import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import Glibc
import NComputerKit

let usage = """
USAGE: ncomputerctl <command> [--config <file>]

Adds, lists, changes, updates and removes the computers ncomputerd serves; ncomputerd sees each change at once. Run it as the
account ncomputerd runs as: yourself for your own user service, or as with sudo -u ncomputerd ncomputerctl list.

COMMANDS:
  add <name> <user@host[:port]>  Adds a computer reached over SSH, once it signs in, trusting the key it answers with.
                                 --key <file>  Signs in with this private key, as ssh-keygen writes it.
                                 --password    Signs in with a password, asked for here.
                                 Neither, for a server that lets the account in as it is.
  list                           Lists the computers, with who each is kept for and whether a newer image is out.
  set <name>                     Changes what a stopped container, Linux, Windows or macOS computer runs with, from its next start:
                                 --cpus N      Processors.
                                 --memory N    Memory, in GB.
                                 --disk N      Disk, in GB: a Windows or Linux disk grows, never shrinks; a macOS disk stays as it was made.
                                 --network on|off
  update <name>                  Moves a container to its image's newest version, keeping people's files. It
                                 stops meanwhile and runs again after, if it ran.
  remove <name>                  Removes a computer and its sign-in.

OPTIONS:
  --version        Show the version and build (also available as the version command).
  --config <file>  ncomputerd's file, which says where it keeps its computers and answers (default:
                   \(NComputerPlaces.current.configuration.path), if there is one).
  --json           Prints one JSON document for scripts, with "version": 1; a failure is {"error", "code"} on
                   standard error. Exit status: 0 done, 1 refused or failed, 64 used wrongly, 69 ncomputerd not running.
"""

NoodleBuild.server.reportVersionIfRequested()
var arguments = Array(CommandLine.arguments.dropFirst())
let json = CommandOutput.json(&arguments)

/// Says what went wrong, as the error object with --json, and ends with its status.
func fail(_ message: String, code: CommandOutput.Code = .invalid) -> Never {
    let text = json ? CommandOutput.error(message, code: code) : "ncomputerctl: \(message)"
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code.status)
}

/// Says an answer: `value` as the document with --json, else `text`.
func answer(_ text: @autoclosure () -> String, document value: [String: Any]) {
    print(json ? ((try? CommandOutput.document(value)) ?? "{}") : text())
}
var file: URL?
var key: String?
var password = false
var cpus: Int?, memory: Int?, disk: Int?, network: Bool?
var words: [String] = []
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--config":
        guard !arguments.isEmpty else { fail("--config needs a file.") }
        file = URL(fileURLWithPath: arguments.removeFirst())
    case "--key":
        guard !arguments.isEmpty else { fail("--key needs a file.") }
        key = arguments.removeFirst()
    case "--password": password = true
    case "--cpus", "--memory", "--disk":
        guard let value = arguments.first.flatMap(Int.init), value > 0 else { fail("\(argument) needs a number.") }
        arguments.removeFirst()
        switch argument {
        case "--cpus": cpus = value
        case "--memory": memory = value
        default: disk = value
        }
    case "--network":
        guard let value = arguments.first, ["on", "off"].contains(value) else { fail("--network needs on or off.") }
        arguments.removeFirst()
        network = value == "on"
    case "--help", "-h": print(usage); exit(0)
    default:
        if argument.hasPrefix("--") { fail("ncomputerctl has no option \(argument).\n\n\(usage)") }
        words.append(argument)
    }
}
guard let command = words.first else { print(usage); exit(0) }

// Where ncomputerd's file puts it, unless an option says otherwise.
let configuration: NComputerConfiguration
do { configuration = try NComputerConfiguration.load(file, places: .current, trusting: "ncomputerd") } catch {
    fail(error.localizedDescription)
}
let data = configuration.data
let socket = configuration.socket

guard access(data.path, W_OK) == 0 || (errno == ENOENT && access(data.deletingLastPathComponent().path, W_OK) == 0) else {
    fail("cannot change \(data.path). Run ncomputerctl as ncomputerd's account, as with sudo -u ncomputerd ncomputerctl \(command).",
         code: .notAllowed)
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
        answer("Added \(added.name), \(added.ssh?.address ?? "").",
               document: ["computer": ["id": added.id, "name": added.name, "address": added.ssh?.address ?? ""]])
    case "list":
        let all = try computers.library.load()
        answer(all.isEmpty ? "No computers yet. Add one with ncomputerctl add." : all.map { computer in
            let owner = computer.hubOwner.map { ", kept for \($0.name)" } ?? ""
            let update = computers.imageUpdateAvailable(computer.id) ? ", newer image out: ncomputerctl update \(computer.name)" : ""
            let resources = computer.kind == .ssh ? "" : ", \(computer.cpuCount) CPUs, \(computer.memoryGiB) GB memory, \(computer.diskGiB) GB disk"
            return "\(computer.name)\t\(computer.ssh?.address ?? computer.release ?? computer.kind.title)\(resources)\(owner)\(update)"
        }.joined(separator: "\n"), document: ["computers": all.map { computer -> [String: Any] in
            var fields: [String: Any] = ["id": computer.id, "name": computer.name, "kind": computer.kind.title,
                                         "imageUpdate": computers.imageUpdateAvailable(computer.id)]
            if let release = computer.release { fields["release"] = release }
            if let address = computer.ssh?.address { fields["address"] = address } else {
                fields["cpus"] = computer.cpuCount; fields["memoryGiB"] = computer.memoryGiB; fields["diskGiB"] = computer.diskGiB
                fields["network"] = computer.networkEnabled
            }
            if let owner = computer.hubOwner { fields["keptFor"] = owner.name }
            return fields
        }])
    case "set":
        guard words.count == 2 else { throw ComputerError("Use ncomputerctl set <name> --cpus N --memory GB --disk GB --network on|off.") }
        let computer = try computers.named(words[1])
        var request = ComputerRequest(.update, computerID: computer.id)
        request.computer = ComputerDraft(name: computer.name, cpus: cpus, memoryGiB: memory, diskGiB: disk, networkEnabled: network)
        guard request.computer?.changesResources == true else { throw ComputerError("Say what to change: --cpus, --memory, --disk or --network.") }
        // ncomputerd does it, as it knows whether the computer runs.
        _ = try await ComputerConnection.call(request, socket: socket) { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }
        let changed = try computers.library.load().first { $0.id == computer.id } ?? computer
        answer("\(changed.name): \(changed.cpuCount) CPUs, \(changed.memoryGiB) GB memory, \(changed.diskGiB) GB disk, network \(changed.networkEnabled ? "on" : "off"), from its next start.",
               document: ["computer": ["id": changed.id, "name": changed.name, "cpus": changed.cpuCount, "memoryGiB": changed.memoryGiB,
                                       "diskGiB": changed.diskGiB, "network": changed.networkEnabled]])
    case "update":
        guard words.count == 2 else { throw ComputerError("Use ncomputerctl update <name>.") }
        let computer = try computers.named(words[1])
        // ncomputerd does it, as it knows whether the computer runs; this says how it goes meanwhile.
        let authenticate: @Sendable (Int32) throws -> String = { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }
        let socket = socket
        let watch = Task {
            // A script waits for the one document at the end.
            guard !json else { return }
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
        if !json { print("Updating \(computer.name)…") }
        let reply = try await ComputerConnection.call(ComputerRequest(.updateImage, computerID: computer.id), socket: socket,
                                                     authenticate: authenticate)
        answer(reply.message ?? "Done.", document: ["message": reply.message ?? "Done."])
    case "remove":
        guard words.count == 2 else { throw ComputerError("Use ncomputerctl remove <name>.") }
        try await computers.remove(named: words[1])
        answer("Removed \(words[1]).", document: ["message": "Removed \(words[1])."])
    default:
        throw ComputerError("ncomputerctl has no command \(command).\n\n\(usage)")
    }
}

let done = DispatchSemaphore(value: 0)
Task { @MainActor in
    do { try await run() } catch {
        let unavailable = (error as? ComputerBridgeError)?.unavailable == true
        fail(error.localizedDescription, code: unavailable ? .notRunning : .init(refusal: error.localizedDescription))
    }
    done.signal()
}
// The work runs on the main actor; the main thread serves it until it is done.
while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
