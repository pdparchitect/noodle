// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import AppletService
import Foundation
import Glibc
import NAppletKit
import NoodleWPE
import SurfaceEncoding
import TrustedFiles

NoodleBuild.server.reportVersionIfRequested()

let usage = """
USAGE: nappletd [--config <file>] [--client <account> ...]

Runs bots' noodlets for noodled, which reaches it over its socket, as Noodle Applet does for Noodle Hub on a Mac.

As its own account's system service it keeps to /run/nappletd and /var/lib/nappletd; as someone's user service, to
their runtime folder and ~/.local/share/nappletd. Its file, nappletd.yaml, may say otherwise, with data, socket and
clients, and openh264: false keeps it from downloading Cisco's OpenH264, which live views are encoded with.

OPTIONS:
  --version           Show the version and build.
  --config <file>     Its file (default: \(ServicePlaces.current("nappletd").configuration.path), if there is one).
  --client <account>  An account that may run noodlets here, such as noodled (default: noodled). Repeat for more.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("nappletd: \(message)\n".utf8))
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
    default: fail("nappletd has no option \(argument).\n\n\(usage)")
    }
}
let configuration: NAppletConfiguration
do { configuration = try NAppletConfiguration.load(file, places: .current("nappletd"), trusting: "nappletd") }
catch { fail(error.localizedDescription) }

print(NoodleBuild.server.startup("nappletd", configuration: file ?? ServicePlaces.current("nappletd").configuration,
                                 data: configuration.data, socket: configuration.socket,
                                 capabilities: "OpenH264 allowed \(configuration.openH264)"))

// Its own account and each client that exists here; each acts for the Hub's people, as noodled does.
var users: Set<uid_t> = [getuid()]
for name in named.isEmpty ? configuration.clients : named {
    guard let entry = getpwnam(name) else {
        print("nappletd: there is no account named \(name); it cannot run noodlets until it exists and nappletd restarts.")
        continue
    }
    users.insert(entry.pointee.pw_uid)
}

if let problem = WPEWebKit.sandboxProblem() { fail(problem) }

let data = configuration.data
let host: NAppletHost
let openH264 = configuration.openH264
// The WebKit Noodle Server Applet carries, beside nappletd wherever a link to it is.
let webkit = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("webkit")
do {
    host = try MainActor.assumeIsolated {
        try NAppletHost(data: data, webkit: webkit, openH264: OpenH264(data: data, allowed: openH264, service: "nappletd"))
    }
}
catch { fail("cannot keep noodlets in \(data.path): \(error.localizedDescription)") }

try? FileManager.default.createDirectory(at: configuration.socket.deletingLastPathComponent(), withIntermediateDirectories: true)
let allowed = users
let server: AppletConnectionServer
do {
    // Anyone may reach the socket; the kernel says who connected, and only the accounts allowed are answered.
    server = try AppletConnectionServer(
        socket: configuration.socket, permissions: 0o666,
        authenticate: { fd in
            _ = try AppletConnection.authenticatePeer(fd, users: allowed)
            return NAppletHost.hub
        },
        handler: { request, caller in await host.respond(request, caller: caller, file: nil) },
        handover: { request, caller, file in await host.respond(request, caller: caller, file: file) },
        surface: { request, caller, socket in await host.watch(request, caller: caller, socket: socket) })
} catch { fail("cannot serve \(configuration.socket.path): \(error.localizedDescription)") }
print("nappletd: running noodlets from \(data.path) at \(configuration.socket.path)")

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
