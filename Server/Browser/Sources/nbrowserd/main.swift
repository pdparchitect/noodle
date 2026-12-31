// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import BrowserBridge
import Foundation
import Glibc
import NBrowserKit
import NoodleWPE
import SurfaceEncoding
import TrustedFiles

NoodleBuild.server.reportVersionIfRequested()

let usage = """
USAGE: nbrowserd [--config <file>] [--client <account> ...]

Runs the browsers noodled lends its bots and people, which it reaches over its socket, as Noodle Browser does for
Noodle Hub on a Mac.

As its own account's system service it keeps to /run/nbrowserd and /var/lib/nbrowserd; as someone's user service, to
their runtime folder and ~/.local/share/nbrowserd. Its file, nbrowserd.yaml, may say otherwise, with data, socket and
clients; local-network: true lets pages reach this machine's network, and openh264: false keeps it from downloading
Cisco's OpenH264, which live views are encoded with.

OPTIONS:
  --version           Show the version and build.
  --config <file>     Its file (default: \(ServicePlaces.current("nbrowserd").configuration.path), if there is one).
  --client <account>  An account that may use its browsers, such as noodled (default: noodled). Repeat for more.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("nbrowserd: \(message)\n".utf8))
    exit(1)
}

// Under systemd the output is a pipe; each line reaches the journal as it is written.
setvbuf(stdout, nil, _IOLBF, 0)

var arguments = CommandLine.arguments.dropFirst()
var file: URL?, named: [String] = []
while let argument = arguments.popFirst() {
    switch argument {
    case "--config", "--client":
        guard let value = arguments.popFirst() else { fail("\(argument) needs a value.\n\n\(usage)") }
        if argument == "--config" { file = URL(fileURLWithPath: value) } else { named.append(value) }
    case "--help", "-h": print(usage); exit(0)
    default: fail("nbrowserd has no option \(argument).\n\n\(usage)")
    }
}
let configuration: NBrowserConfiguration
do { configuration = try NBrowserConfiguration.load(file, places: .current("nbrowserd"), trusting: "nbrowserd") }
catch { fail(error.localizedDescription) }

print(NoodleBuild.server.startup("nbrowserd", configuration: file ?? ServicePlaces.current("nbrowserd").configuration,
                                 data: configuration.data, socket: configuration.socket,
                                 capabilities: "OpenH264 allowed \(configuration.openH264), local network \(configuration.localNetwork)"))

// Its own account and each client that exists here; each acts for the Hub's people, as noodled does.
var users: Set<uid_t> = [getuid()]
for name in named.isEmpty ? configuration.clients : named {
    guard let entry = getpwnam(name) else {
        print("nbrowserd: there is no account named \(name); it cannot use browsers until it exists and nbrowserd restarts.")
        continue
    }
    users.insert(entry.pointee.pw_uid)
}

if let problem = WPEWebKit.sandboxProblem() { fail(problem) }

let data = configuration.data
// Files a client hands over with its transfers, in a folder only nbrowserd opens.
let transfers = data.appendingPathComponent("Transfers", isDirectory: true)
let host: NBrowserHost
// The WebKit Noodle Server Browser carries, beside nbrowserd wherever a link to it is.
let webkit = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("webkit")
do {
    host = try MainActor.assumeIsolated {
        try FileManager.default.createDirectory(at: transfers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try NBrowserHost(data: data, transfers: transfers, webkit: webkit,
                         localNetwork: configuration.localNetwork,
                         openH264: OpenH264(data: data, allowed: configuration.openH264, service: "nbrowserd"))
    }
}
catch { fail("cannot keep browsers in \(data.path): \(error.localizedDescription)") }

try? FileManager.default.createDirectory(at: configuration.socket.deletingLastPathComponent(), withIntermediateDirectories: true)
let allowed = users
let server: BrowserConnectionServer
do {
    // Anyone may reach the socket; the kernel says who connected, and only the accounts allowed are answered.
    server = try BrowserConnectionServer(
        socket: configuration.socket, permissions: 0o666, transfers: transfers,
        authenticate: { fd in
            _ = try BrowserConnection.authenticatePeer(fd, users: allowed)
            return NBrowserHost.hub
        },
        handler: { request, caller in await host.respond(request, caller: caller) },
        surface: { request, caller, socket in await host.respond(request, caller: caller, surface: socket) })
} catch { fail("cannot serve \(configuration.socket.path): \(error.localizedDescription)") }
print("nbrowserd: running browsers from \(data.path) at \(configuration.socket.path)")

// Stops its pages before it goes, as a service is stopped.
var signalSources: [any DispatchSourceSignal] = []
for signal in [SIGTERM, SIGINT] {
    Glibc.signal(signal, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
    source.setEventHandler {
        MainActor.assumeIsolated { host.shutdown() }
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}
withExtendedLifetime(server) { dispatchMain() }
