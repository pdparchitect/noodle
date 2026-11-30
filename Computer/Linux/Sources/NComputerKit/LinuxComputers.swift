import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import NIOCore

/// The computers ncomputerd keeps and serves: the administrator adds them with ncomputer, and clients (noodled for its
/// bots, `ncomputer mcp` for agents) use them over the Bridge protocol. Each is a folder in `data`, as Noodle Computer
/// keeps them on a Mac, read again for every request so what ncomputer changes is seen at once.
///
/// This is ncomputerd's own request dispatcher. Noodle Computer's `ComputerProvider` on the Mac answers the same
/// requests; until both hosts share one dispatcher, a change to how a request is answered goes into both.
@MainActor public final class LinuxComputers {
    public let library: ComputerLibrary
    let secrets: SSHSecretStore
    /// The computers running now, each one signed-in connection that its shells share.
    private var runs: [UUID: SSHRun] = [:]
    let terminals = ClientTerminals()
    private var idle = ComputerIdleWatch()
    public var now: () -> Date = Date.init

    public init(data: URL) throws {
        library = try ComputerLibrary(root: data)
        secrets = .files(in: data.appendingPathComponent("Secrets", isDirectory: true))
    }

    /// What this provider does, so a client asks only for that: no file transfers or live views yet.
    static var capabilities: ComputerCapabilities {
        var capabilities = ComputerCapabilities()
        capabilities.features.subtract(["file-transfer-v1", SurfaceSocket.feature])
        return capabilities
    }

    // MARK: The administrator's

    /// Adds a computer reached over SSH, once it signs in, trusting the key it answers with.
    public func addSSH(name: String, address: String, secret: SSHSecret?) async throws -> Computer {
        var destination = try SSHDestination(address: address)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard try !library.load().contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw ComputerError("There is already a computer named \(trimmed).")
        }
        let connection = try await SSHConnection.connect(to: destination, secret: secret)
        destination.hostKey = connection.hostKey
        connection.close()
        destination.credential = secret?.credential
        var computer = Computer(name: trimmed, kind: .ssh)
        computer.ssh = destination
        try computer.validate()
        if let secret { try secrets.save(secret, computer.id) }
        do {
            // An SSH computer keeps nothing but its record; the folder is staged, then put in place whole.
            try FileManager.default.createDirectory(at: library.stagingDirectory(for: computer.id), withIntermediateDirectories: false)
            return try library.commit(computer)
        } catch {
            try? FileManager.default.removeItem(at: library.stagingDirectory(for: computer.id))
            secrets.delete(computer.id)
            throw error
        }
    }

    /// Removes a computer, by name, with its sign-in. One that is running stops first.
    public func remove(named name: String) async throws {
        guard let computer = try library.load().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ComputerError("There is no computer named \(name).")
        }
        await stop(computer.id)
        try FileManager.default.removeItem(at: library.directory(for: computer.id))
        secrets.delete(computer.id)
    }

    // MARK: Clients'

    /// Answers a client, with what went wrong as the answer's error.
    public func respond(_ request: ComputerRequest, peer: String) async -> ComputerResponse {
        do { return try await handle(request, peer: peer) } catch { return ComputerResponse(error: error.localizedDescription) }
    }

    /// Answers a client. `peer` names the account that asked, as the connection's check named it.
    public func handle(_ request: ComputerRequest, peer: String) async throws -> ComputerResponse {
        let owner = peer + ":" + (request.agentID?.uuidString ?? "human")
        // A computer ncomputer removed while it ran is let go.
        let current = Set(try served().map(\.id))
        for (id, run) in runs where !current.contains(id) {
            runs[id] = nil
            run.connection.close()
        }
        prune()
        switch request.operation {
        case .terminalResolve:
            guard let terminal = terminals.terminal(request.terminalID), terminal.owner == owner else {
                throw ComputerBridgeError("Terminal session is unavailable or belongs to another agent.")
            }
            var response = ComputerResponse()
            response.computerID = terminal.computerID
            return response
        case .list:
            var response = request.capabilitiesOnly == true ? ComputerResponse() : ComputerResponse(computers: try served().map(remote))
            response.capabilities = Self.capabilities
            return response
        case .idle:
            var response = ComputerResponse()
            response.idle = idle.due(for: peer, at: now()) { id in
                guard runs[id] != nil, let computer = try? served().first(where: { $0.id == id }) else { return nil }
                return .init(name: computer.name, watched: false)
            }
            return response
        case .templates:
            // Clients make no computers here yet; the administrator adds them.
            var response = ComputerResponse()
            response.templates = []
            return response
        case .create:
            throw ComputerBridgeError("Add computers on this server with ncomputer.")
        default:
            break
        }

        guard var computer = try served().first(where: { $0.id == request.computerID }) else {
            throw ComputerBridgeError("This computer no longer exists or is not supported by this provider version.")
        }
        let id = computer.id
        // Bots name themselves. A person's start is not watched.
        let agentStarts = request.operation == .start && runs[id] == nil && request.agentID != nil
        if ![.start, .stop, .setOwner, .update, .revoke].contains(request.operation) { idle.used(id, at: now()) }

        switch request.operation {
        case .setOwner:
            computer.hubOwner = request.owner.map { HubOwner(id: $0.id, name: $0.name) }
            computer.hub = request.owner != nil ? true : computer.hub
            try library.save(computer)
            return .init()
        case .update:
            guard let draft = request.computer else { throw ComputerBridgeError("Missing computer details.") }
            computer.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            computer.description = draft.description
            var appearance = computer.appearance ?? ComputerAppearance()
            if let symbol = draft.symbol { appearance.iconSymbol = symbol }
            if let colour = draft.colour { appearance.iconColour = colour }
            computer.appearance = appearance
            try computer.validate()
            return ComputerResponse(computers: [remote(try library.save(computer))])
        case .delete:
            throw ComputerBridgeError("Remove this computer on its server with ncomputer.")
        case .stop:
            await stop(id)
            idle.stopped(id)
            return ComputerResponse(computers: [remote(computer)])
        case .revoke:
            await terminals.revoke(owner: owner, on: id)
            return .init()
        case .start:
            _ = try await start(computer)
            if agentStarts { idle.started(id, caller: peer, agentID: request.agentID, at: now()) }
            return .init()
        case .surfaceStream:
            throw ComputerBridgeError("This computer cannot be shown live yet.")
        default:
            break
        }

        guard let run = runs[id] else {
            throw ComputerBridgeError("Computer is stopped. Start it first, as with computer start --computer \(id.uuidString).")
        }
        if request.operation.isFileTransfer {
            throw ComputerBridgeError("This computer cannot move files yet. Use its terminal instead.")
        }
        switch request.operation {
        case .terminalOpen:
            await terminals.sweep(at: now(), watched: { _ in false })
            try terminals.checkRoom(on: id)
            let shell = try await SSHClientShell.open(on: run.connection)
            guard runs[id] === run else {
                await shell.close()
                throw ComputerBridgeError("The computer stopped while opening its terminal.")
            }
            let terminal = terminals.add(shell, computer: id, owner: owner, person: false, run: run, at: now())
            return .init(terminalID: terminal, offset: 0, exited: false)
        case .terminalList:
            var response = ComputerResponse()
            response.terminals = await terminals.list(of: owner, on: id)
            return response
        case .preview:
            // A card shows the bot's terminal: the one named, else its only open one.
            if let named = request.terminalID { _ = try terminals.owned(named, by: owner, on: id, run: run) }
            let shown = try ComputerPresentation.terminal(explicit: request.terminalID, active: Array(terminals.open(of: owner, on: id).keys))
            let (_, terminal) = try terminals.owned(shown, by: owner, on: id, run: run)
            terminal.touched = now()
            var response = try await terminal.shell.recent(8000)
            response.terminalID = shown
            response.exited = terminal.shell.exited
            response.computerID = id
            response.view = "terminal"
            return response
        default:
            break
        }

        let (terminalID, terminal) = try terminals.owned(request.terminalID, by: owner, on: id, run: run)
        terminal.touched = now()
        switch request.operation {
        case .terminalRead:
            var response = try await terminal.shell.read(from: request.offset ?? 0)
            response.terminalID = terminalID
            response.exited = terminal.shell.exited
            return response
        case .terminalWrite:
            guard !terminal.shell.exited else { throw ComputerBridgeError("This shell has exited. Open a new terminal session.") }
            try await terminal.shell.write(request.data ?? Data())
        case .terminalResize:
            try await terminal.shell.resize(columns: request.columns ?? 120, rows: request.rows ?? 30)
        case .terminalClose:
            await terminals.close(terminalID)
        default:
            throw ComputerBridgeError("Unsupported computer operation.")
        }
        return .init()
    }

    /// Closes agents' shells left idle, as Noodle Computer does every five minutes.
    public func sweep() async {
        prune()
        await terminals.sweep(at: now(), watched: { _ in false })
    }

    // MARK: Running

    /// The computers clients may use: those reached over SSH, for now.
    private func served() throws -> [Computer] {
        try library.load().filter { $0.kind == .ssh }
    }

    private func start(_ computer: Computer) async throws -> SSHRun {
        if let run = runs[computer.id] { return run }
        guard let destination = computer.ssh else { throw ComputerBridgeError("This computer has no address.") }
        let secret = destination.credential == nil ? nil : try secrets.load(computer.id)
        if destination.credential != nil, secret == nil {
            throw ComputerBridgeError("This computer's sign-in is missing. Add it again with ncomputer.")
        }
        let connection = try await SSHConnection.connect(to: destination, secret: secret)
        if let run = runs[computer.id] {
            // Another request started it meanwhile.
            connection.close()
            return run
        }
        let run = SSHRun(connection: connection)
        runs[computer.id] = run
        connection.closed.whenComplete { [weak self, weak run] _ in
            Task { @MainActor in
                guard let self, let run, self.runs[computer.id] === run else { return }
                self.runs[computer.id] = nil
                self.prune()
            }
        }
        return run
    }

    private func stop(_ id: UUID) async {
        guard let run = runs.removeValue(forKey: id) else { return }
        prune()
        run.connection.close()
    }

    /// Forgets shells whose computer stopped or started again.
    private func prune() {
        terminals.prune { [runs] terminal in runs[terminal.computerID] === terminal.run }
    }

    private func remote(_ computer: Computer) -> RemoteComputer {
        let appearance = computer.appearance
        let icon = appearance?.iconImage
        return RemoteComputer(id: computer.id, name: computer.name, description: computer.description, kind: computer.displayType,
                              state: runs[computer.id] == nil ? "Stopped" : "Running",
                              symbol: appearance?.iconSymbol ?? computer.displaySymbol, colour: appearance?.iconColour ?? 0,
                              icon: (icon?.count ?? 0) <= 65_536 ? icon : nil, hasWebDisplay: false,
                              owner: computer.hubOwner.map { ComputerOwner(id: $0.id, name: $0.name) })
    }
}

/// A computer while it runs: one signed-in SSH connection.
final class SSHRun {
    let connection: SSHConnection
    init(connection: SSHConnection) { self.connection = connection }
}
