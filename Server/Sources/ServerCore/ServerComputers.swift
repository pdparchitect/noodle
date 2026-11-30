#if os(Linux)
import ComputerBridge
import Foundation
import Glibc
import HubCompanions
import HubCore
import HubWire
import NoodleCore

/// The computers a server on Linux lends its bots, from Noodle Computer on the same machine, ncomputerd. The server
/// asks only the socket its account answers, and keeps whose each computer is and which bots may use it.
enum ServerComputers {
    @MainActor static func make(_ computers: ServerConfiguration.Computers, root: URL, access: HubAccess,
                                tools: ToolProviderRegistry, assignments: ToolAssignmentStore) -> HubComputers {
        let socket = computers.socket, account = computers.account, transfers = computers.transfers
        return HubComputers(root: root, access: access, tools: tools, assignments: assignments, stagingRoot: { transfers },
                            call: { request in
            // Looked up for each call, so ncomputerd can be installed after the server started.
            let provider = try user(named: account)
            return try await ComputerConnection.call(request, socket: socket) { try ComputerConnection.authenticatePeer($0, users: [provider]) }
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
