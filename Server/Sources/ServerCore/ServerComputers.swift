// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import ComputerBridge
import Foundation
import Glibc
import HubCompanions
import HubCore
import HubWire
import NoodleCore

/// The computers a server on Linux lends its bots, from Noodle Computer on the same machine, ncomputerd. The server
/// asks only the socket its account answers, and keeps whose each computer is and which bots may use it. Files a bot
/// moves wait in the server's own folder, and each is handed to ncomputerd on its request's connection, as the two
/// are separate accounts on a server.
enum ServerComputers {
    @MainActor static func make(_ computers: ServerConfiguration.Computers, root: URL, access: HubAccess,
                                tools: ToolProviderRegistry, assignments: ToolAssignmentStore) -> HubComputers {
        let socket = computers.socket, account = computers.account
        let staging = root.appendingPathComponent("Computer transfers", isDirectory: true)
        return HubComputers(root: root, access: access, tools: tools, assignments: assignments, stagingRoot: {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return staging
        }, call: { request in
            // Looked up for each call, so ncomputerd can be installed after the server started.
            let provider = try user(named: account)
            let authenticate: @Sendable (Int32) throws -> String = { try ComputerConnection.authenticatePeer($0, users: [provider]) }
            if request.operation.isFileTransfer {
                var handshake = ComputerRequest(.list)
                handshake.capabilitiesOnly = true
                let capabilities = try await ComputerConnection.call(handshake, socket: socket, authenticate: authenticate).capabilities
                guard capabilities?.features.contains(ComputerCapabilities.transferHandover) == true else {
                    throw ComputerBridgeError("Update Noodle Computer on this server to move files to and from its computers.")
                }
            }
            return try await ComputerConnection.call(request, socket: socket, staging: staging, authenticate: authenticate)
        }, openSurface: { request in
            let provider = try user(named: account)
            return try await ComputerConnection.openSurface(request, socket: socket) { try ComputerConnection.authenticatePeer($0, users: [provider]) }
        })
    }

    /// The account Noodle Computer runs as, by its name.
    static func user(named name: String) throws -> uid_t {
        guard let entry = getpwnam(name) else {
            throw ComputerBridgeError("Noodle Computer is not installed here: there is no account named \(name).", unavailable: true)
        }
        return entry.pointee.pw_uid
    }
}
#endif
