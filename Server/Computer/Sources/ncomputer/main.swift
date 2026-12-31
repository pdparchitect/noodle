// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import ComputerBridge
import ComputerTool
import Foundation
import Glibc
import NComputerKit
import NoodleExternalTools

NoodleBuild.server.reportVersionIfRequested()

/// ncomputer: Noodle Computer's computers for people and agents on this machine, as commands and as an MCP server. It
/// is the Mac's noodle-computer, the same client (ComputerTool's ComputerClient), reaching ncomputerd's socket as the
/// account it runs as instead of the Mac app's.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ncomputer: \(message)\n".utf8))
    exit(1)
}

// Where ncomputerd answers: its file's socket, as ncomputerd and noodled read it; the rest is the client's.
var arguments = Array(CommandLine.arguments.dropFirst())
var file: URL?
while let index = arguments.firstIndex(of: "--config") {
    guard index + 1 < arguments.count else { fail("--config needs a value.") }
    file = URL(fileURLWithPath: arguments[index + 1])
    arguments.removeSubrange(index...(index + 1))
}

func client() throws -> ComputerClient {
    let socket = try NComputerConfiguration.load(file, places: .current).socket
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

exit(await ComputerCommandLine.run(arguments, name: "ncomputer", version: NoodleBuild.server.version,
                                   help: "Options for every command: --config FILE (ncomputerd's file, which says where it answers).",
                                   client: client))
