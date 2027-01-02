// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import Foundation
#if os(Windows)
import WindowsPOSIX
import WinSDK
#endif
import HubWire
import NoodleCore
import NoodleHarnessExecution
import HubLink
import ServerCore

NoodleBuild.server.reportVersionIfRequested()

// Each bot's workspace links its messenger to noodled, which is the messenger when started under that name.
if MessengerCLI.shouldHandle() {
    let result = MessengerCLI.run()
    FileHandle.standardOutput.write(Data(result.standardOutput.utf8))
    FileHandle.standardError.write(Data(result.standardError.utf8))
    exit(result.exitCode)
}

let usage = """
USAGE: noodled <command> [--config <path>]

COMMANDS:
  version          Show the version and build.
  setup            Sets up this Linux machine as a Noodle Server, step by step, asking before each change.
  run              Serves devices until stopped.

OPTIONS:
  --version          Show the version and build.
  --config <path>    The configuration file (default: \(ServerConfiguration.defaultFile.path)).
"""

#if !os(Windows)
// Under systemd the output is a pipe, which the journal would otherwise see only when noodled stops.
ServerOutput.writeEachLine(stdout)
#endif

var arguments = Array(CommandLine.arguments.dropFirst())
var configurationFile = ServerConfiguration.defaultFile
if let index = arguments.firstIndex(of: "--config") {
    guard index + 1 < arguments.count else {
        FileHandle.standardError.write(Data("--config needs the path to a configuration file.\n".utf8))
        exit(64)
    }
    configurationFile = URL(fileURLWithPath: arguments[index + 1])
    arguments.removeSubrange(index...index + 1)
}

/// What stops the server and what the admin asks it, kept for as long as it runs.
#if os(Windows)
nonisolated(unsafe) var stopping: (() -> Void)?
#else
nonisolated(unsafe) var stopping: [any DispatchSourceSignal] = []
#endif
nonisolated(unsafe) var control: ServerControl?

/// The configuration, or the reasons it cannot be used, printed before exiting.
func loadConfiguration() -> ServerConfiguration {
    do {
        let configuration = try ServerConfiguration(contentsOf: configurationFile)
        let problems = configuration.problems()
        guard problems.isEmpty else {
            print("\(configurationFile.path) has \(problems.count == 1 ? "a problem" : "\(problems.count) problems"):")
            problems.forEach { print("  \($0)") }
            exit(1)
        }
        return configuration
    } catch {
        print("\(configurationFile.path): \(error.localizedDescription)")
        exit(1)
    }
}

switch arguments.first {
#if os(Linux)
case "--probe-sandbox":
    // Setup runs this as the service account. No server, socket or configuration is needed.
    if let failure = HarnessSandbox().probeFailure() {
        if failure.appArmor { exit(ServerService.profileNeeded) }
        print("Installed sandbox check failed: " + failure.message.split(whereSeparator: \.isNewline).joined(separator: " "))
        exit(ServerService.probeReportedFailure)
    }
    exit(0)
#endif
case "run":
    let configuration = loadConfiguration()
    #if os(Linux) || os(macOS) || os(Windows)
    let sandboxProblem = PlatformHarnessIsolation().problem()
    let currentGroups = BotGroups.current()
    let capabilities = configuration.startupCapabilities(sandboxProblem: sandboxProblem, groups: currentGroups)
    print(NoodleBuild.server.startup("noodled", configuration: configurationFile, data: configuration.data,
                                     socket: configuration.socket, capabilities: capabilities))
    if let problem = sandboxProblem {
        print("noodled could not start: \(problem)")
        exit(1)
    }
    #endif
    // Bots held to the file's limits, in groups made before anything of theirs starts.
    var groups: BotGroups?
    if configuration.limitsBots {
        #if os(Linux)
        guard let found = currentGroups else {
            print("noodled could not start: this machine has no control groups to hold bots to the file's limits.")
            exit(1)
        }
        if let problem = found.problem() {
            print("noodled could not start: \(problem)")
            exit(1)
        }
        do { try found.prepare(limits: configuration.limits) } catch {
            print("noodled could not start: \(error.localizedDescription)")
            exit(1)
        }
        groups = found
        #else
        print("noodled holds bots to limits only on Linux, so the file's limits are not kept here.")
        #endif
    }
    #if os(Linux) || os(Windows)
    let listen = QUICListener.listen(certificates: configuration.data.appendingPathComponent("Link/Certificates", isDirectory: true))
    #else
    let listen = LinkServer.listen
    #endif
    Task { @MainActor in
        do {
            let hub = try ServerHub(configuration: configuration, listen: listen, groups: groups, allowCallPush: configuration.callPush)
            try await hub.start()
            guard case .listening(let port) = hub.link.state else {
                print("noodled could not start: \(hub.link.state)")
                exit(1)
            }
            let asked = ServerControl(hub: hub, socket: configuration.socket)
            try asked.start()
            control = asked
            let people = hub.access.users.count
            print("noodled serves \(configuration.name) on port \(port), for \(people) \(people == 1 ? "person" : "people").")
            #if os(Linux)
            if let notice = ServerAdminCommands.callNotice(configuration) { print(notice) }
            #endif
            #if os(Windows)
            // Ctrl+C, Ctrl+Break and the console closing.
            stopping = {
                asked.stop()
                hub.stop()
                exit(0)
            }
            SetConsoleCtrlHandler({ _ in
                DispatchQueue.main.async { stopping?() }
                return true
            }, true)
            #else
            for signal in [SIGINT, SIGTERM] {
                Foundation.signal(signal, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
                source.setEventHandler {
                    asked.stop()
                    hub.stop()
                    exit(0)
                }
                source.resume()
                stopping.append(source)
            }
            #endif
        } catch {
            print("noodled could not start: \(error.localizedDescription)")
            exit(1)
        }
    }
    dispatchMain()
case "setup":
    #if !os(Linux)
    print("noodled setup is for Linux. Here, write \(configurationFile.path) from the example beside noodled, then run noodlectl check and noodled run.")
    exit(1)
    #else
    guard getuid() == 0 else {
        print("Run setup as root: sudo \(CommandLine.arguments[0]) setup")
        exit(1)
    }
    let running = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let paths = SetupPaths.standard(running: running)
    // The service it installs reads this file and no other.
    guard configurationFile.path == paths.configuration.path else {
        print("setup writes \(paths.configuration.path), which the service reads; leave out --config.")
        exit(64)
    }
    do {
        try ServerSetup(conversation: ConsoleConversation(), system: LiveSetupSystem(), paths: paths).run()
    } catch {
        print(error.localizedDescription)
        exit(1)
    }
    #endif
case "help", "--help", "-h", nil:
    print(usage)
default:
    FileHandle.standardError.write(Data("noodled has no command \(arguments[0]).\n\n\(usage)\n".utf8))
    exit(64)
}
