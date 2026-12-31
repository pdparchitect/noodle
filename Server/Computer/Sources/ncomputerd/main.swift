// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import ComputerBridge
import Foundation
import Glibc
import NComputerKit
import SurfaceEncoding

NoodleBuild.server.reportVersionIfRequested()

let usage = """
USAGE: ncomputerd [--config <file>] [--client <account> ...]

Serves the computers in <folder> over the socket, to the accounts named with --client and to its own.

As its own account's system service it keeps to /run/ncomputerd and /var/lib/ncomputerd; as someone's user
service, to their runtime folder and ~/.local/share/ncomputerd. Its file, ncomputerd.yaml, may say otherwise, with
data, socket and clients; ncomputerctl, ncomputer and noodled read the same file, so where it keeps its computers and
answers is said there alone.

OPTIONS:
  --version           Show the version and build.
  --config <file>     Its file (default: \(NComputerPlaces.current.configuration.path), if there is one).
  --client <account>  An account that may use the computers, such as noodled (default: noodled). Repeat for more.
"""

/// Its settings: its file's, with the clients the command line names over them.
struct Options {
    var configurationFile: URL
    var socket: URL
    var data: URL
    var clients: [String]
    var openH264: Bool

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(_ name: String) throws -> String {
            guard let value = rest.popFirst() else { throw ComputerBridgeError("\(name) needs a value.") }
            return value
        }
        var file: URL?, clients: [String] = []
        while let argument = rest.popFirst() {
            switch argument {
            case "--config": file = URL(fileURLWithPath: try value(argument))
            case "--client": clients.append(try value(argument))
            case "--help", "-h": print(usage); exit(0)
            default: throw ComputerBridgeError("ncomputerd has no option \(argument).")
            }
        }
        let configuration = try NComputerConfiguration.load(file, places: .current, trusting: "ncomputerd")
        configurationFile = file ?? NComputerPlaces.current.configuration
        socket = configuration.socket
        data = configuration.data
        self.clients = clients.isEmpty ? configuration.clients : clients
        openH264 = configuration.openH264
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ncomputerd: \(message)\n".utf8))
    exit(1)
}

// Under systemd the output is a pipe; each line reaches the journal as it is written.
setvbuf(stdout, nil, _IOLBF, 0)
// A computer or client that goes away as it is written to fails that write, and never ends everyone's computers.
signal(SIGPIPE, SIG_IGN)

let options: Options
do { options = try Options(Array(CommandLine.arguments.dropFirst())) } catch { fail("\(error.localizedDescription)\n\n\(usage)") }

// Containers' networks need capabilities a service is given by its unit, or a program by setcap.
let runtimeDescription = MainActor.assumeIsolated { ComputerRuntime.describe(data: options.data) }
let networking = NetworkCapabilities.prepare()
print(NoodleBuild.server.startup("ncomputerd", configuration: options.configurationFile, data: options.data,
                                 socket: options.socket, capabilities: "\(runtimeDescription), container networking \(networking)"))

// Its own account, for ncomputerctl on this machine, and each client that exists here.
var users: Set<uid_t> = [getuid()]
for name in options.clients {
    guard let entry = getpwnam(name) else {
        print("ncomputerd: there is no account named \(name); it cannot use the computers until it exists and ncomputerd restarts.")
        continue
    }
    users.insert(entry.pointee.pw_uid)
}

let computers: LinuxComputers
do {
    computers = try MainActor.assumeIsolated {
        // Container computers' virtual machines keep their sockets beside ncomputerd's own, and Windows', macOS's and
        // Linux's screens are written there too while someone watches, in memory rather than on disk.
        let runtime = options.socket.deletingLastPathComponent()
        let machines = runtime.appendingPathComponent("ncomputerd-vms", isDirectory: true)
        let screens = runtime.appendingPathComponent("ncomputerd-screens", isDirectory: true)
        return try LinuxComputers(data: options.data, windows: QEMUWindows(data: options.data, screens: screens),
                                  macOS: QEMUMacOS(data: options.data, screens: screens),
                                  linux: QEMULinux(data: options.data, screens: screens),
                                  containers: CloudHypervisorContainers(data: options.data, runtime: machines, networking: networking),
                                  openH264: OpenH264(data: options.data, allowed: options.openH264, service: "ncomputerd"))
    }
} catch {
    fail("cannot keep computers in \(options.data.path): \(error.localizedDescription)")
}

try? FileManager.default.createDirectory(at: options.socket.deletingLastPathComponent(), withIntermediateDirectories: true)
let allowed = users
let server: ComputerConnectionServer
do {
    // Anyone may reach the socket; the kernel says who connected, and only the accounts allowed are answered.
    let transfers = MainActor.assumeIsolated { computers.transfers }
    server = try ComputerConnectionServer(socket: options.socket, permissions: 0o666, transfers: transfers,
                                          authenticate: { try ComputerConnection.authenticatePeer($0, users: allowed) },
                                          handler: { request, peer in await computers.respond(request, peer: peer) },
                                          surface: { request, peer, socket in await computers.surface(request, peer: peer, socket: socket) })
} catch { fail("cannot serve \(options.socket.path): \(error.localizedDescription)") }
print("ncomputerd: serving the computers in \(options.data.path) at \(options.socket.path)")

// Agents' shells left idle at their prompt close, as Noodle Computer closes them.
Task { @MainActor in
    while true {
        try? await Task.sleep(for: .seconds(5 * 60))
        await computers.sweep()
    }
}
// Containers' images are checked for newer versions now and every 12 hours, as Noodle Computer checks on the Mac;
// a computer moves to one only when its administrator says, with ncomputerctl update.
Task { @MainActor in
    while true {
        await computers.checkImageUpdates()
        try? await Task.sleep(for: .seconds(12 * 60 * 60))
    }
}
withExtendedLifetime(server) { dispatchMain() }
