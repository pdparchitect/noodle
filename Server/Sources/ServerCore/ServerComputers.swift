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
        }, openSurface: { _ in throw LinkError("This Hub cannot show computers live yet.") })
    }

    /// Lends each person the computers the file names for them, matched by name whatever its case, once ncomputerd
    /// answers, trying again every half minute until it does. A name it does not keep is reported, not guessed at.
    @MainActor static func lend(_ names: [String: [String]], from computers: HubComputers, access: HubAccess) async {
        guard names.values.contains(where: { !$0.isEmpty }) else { return }
        while !Task.isCancelled {
            do {
                let available = try await computers.available()
                for (person, wanted) in names.sorted(by: { $0.key < $1.key }) {
                    guard let user = access.users.first(where: { $0.name == person }) else { continue }
                    for name in wanted {
                        guard let computer = available.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                            print("noodled: Noodle Computer has no computer named \(name) to lend \(person).")
                            continue
                        }
                        try computers.adopt(computer, for: user)
                    }
                }
                return
            } catch {
                print("noodled: cannot lend computers yet: \(error.localizedDescription) Trying again in 30 seconds.")
                try? await Task.sleep(for: .seconds(30))
            }
        }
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
