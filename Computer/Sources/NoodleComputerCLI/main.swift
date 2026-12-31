// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import AppKit
import ComputerBridge
import ComputerExternal
import ComputerTool
import Foundation

NoodleBuild.computer.reportVersionIfRequested()

/// noodle-computer: Noodle Computer for apps outside Noodle, as commands and as an MCP server.
/// It never touches the companion socket Noodle uses; it talks to the app's external socket,
/// and the app decides what each calling app may do.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("noodle-computer: \(message)\n".utf8))
    exit(1)
}

/// Starts Noodle Computer quietly if it is not running, then waits for its external socket.
func connect(_ url: URL) async throws {
    let build = ComputerBuildIdentity.current
    if FileManager.default.fileExists(atPath: url.path) { return }
    if NSRunningApplication.runningApplications(withBundleIdentifier: build.providerID).isEmpty {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        _ = try await NSWorkspace.shared.open([ComputerLaunch.backgroundURL()], withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
    }
    for _ in 0..<150 {
        if FileManager.default.fileExists(atPath: url.path) { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    throw ComputerBridgeError("\(build.appName) is not accepting agents. Turn on “Allow agents” in its Settings, under Agents.")
}

func client() throws -> ComputerClient {
    let build = ComputerBuildIdentity.current
    guard Bundle.main.bundleIdentifier == build.providerID else { throw ComputerBridgeError("Run noodle-computer from inside \(build.appName).") }
    let launcher = try ExternalAncestry.current()
    let team = try ComputerConnection.signingTeam()
    let socket = try ComputerExternal.socketURL()
    return ComputerClient(environment: ProcessInfo.processInfo.environment,
        directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        stagingRoot: { try ComputerExternal.root() }) { request in
        try await connect(socket)
        let data = try JSONEncoder().encode(ExternalEnvelope(launcher: launcher, request: request))
        // The app may ask the person first, so the answer can take a while.
        let answer = try await Task.detached {
            try ExternalConnection.call(data, socket: socket, seconds: request.operation.timeout + 300) { fd in
                try ExternalConnection.requireSigned(fd, identifier: build.providerID, team: team)
            }
        }.value
        return try JSONDecoder().decode(ComputerResponse.self, from: answer)
    }
}

// The same command line as Linux's ncomputer; only how it reaches the app is the Mac's.
let version = NoodleBuild.computer.version
exit(await ComputerCommandLine.run(Array(CommandLine.arguments.dropFirst()), name: "noodle-computer", version: version, client: client))
