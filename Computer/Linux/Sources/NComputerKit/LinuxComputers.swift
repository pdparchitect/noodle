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
    /// Runs Windows computers; nil where ncomputerd makes none.
    private let windows: (any WindowsHost)?
    /// The computers running now, each one signed-in connection that its shells share.
    private var runs: [UUID: SSHRun] = [:]
    /// Computers installing now, with what they are doing.
    private var installing: [UUID: String] = [:]
    /// Computers whose installation failed, with why.
    private var failed: [UUID: String] = [:]
    /// What the bots a computer is assigned to are told next, once, as that it finished installing.
    private var notices: [ComputerIdleNotice] = []
    let terminals = ClientTerminals()
    private var idle = ComputerIdleWatch()
    public var now: () -> Date = Date.init

    /// Where clients stage the files they move to and from computers. Only a client running as ncomputerd's own
    /// account can share it, as noodled in a desktop's user service.
    public let transfers: URL

    public init(data: URL, windows: (any WindowsHost)? = nil, transfers: URL? = nil) throws {
        library = try ComputerLibrary(root: data)
        self.transfers = transfers ?? data.appendingPathComponent("Transfers", isDirectory: true)
        try FileManager.default.createDirectory(at: self.transfers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        secrets = .files(in: data.appendingPathComponent("Secrets", isDirectory: true))
        self.windows = windows
        // Why an installation failed is kept with the computer. One that was under way when ncomputerd stopped never
        // will finish: it is marked so, and its bots are told, once.
        for computer in (try? library.load()) ?? [] where computer.kind == .windows && !computer.installationComplete {
            if let reason = try? String(contentsOf: failure(of: computer.id), encoding: .utf8) {
                failed[computer.id] = reason
            } else {
                fail(computer, because: "ncomputerd stopped while it installed.")
            }
        }
    }

    private func failure(of id: UUID) -> URL { library.directory(for: id).appendingPathComponent("failed") }

    /// Keeps why `computer` did not install, and tells the bots it is assigned to.
    private func fail(_ computer: Computer, because reason: String) {
        failed[computer.id] = reason
        try? reason.write(to: failure(of: computer.id), atomically: true, encoding: .utf8)
        notices.append(ComputerIdleNotice(computerID: computer.id, agentID: nil, note:
            "\(computer.name) could not install Windows: \(reason) Ask whoever made it to delete it and make another.", assigned: true))
    }

    /// The kind of computer clients make here.
    static let windowsTemplate = ComputerTemplateSummary(
        id: "windows", name: "Windows",
        description: "Windows 11 Pro for Arm, with PowerShell for bots. The first one downloads Windows from Microsoft (about 5 GB) and installs it, which takes a while.",
        symbol: "pc")

    /// What this provider does, so a client asks only for that: no live views yet.
    static var capabilities: ComputerCapabilities {
        var capabilities = ComputerCapabilities()
        capabilities.features.remove(SurfaceSocket.feature)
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
            response.idle = notices + idle.due(for: peer, at: now()) { id in
                guard runs[id] != nil, let computer = try? served().first(where: { $0.id == id }) else { return nil }
                return .init(name: computer.name, watched: false)
            }
            notices = []
            return response
        case .templates:
            var response = ComputerResponse()
            response.templates = []
            if let windows {
                if let problem = windows.unavailable() { throw ComputerBridgeError(problem) }
                response.templates = [Self.windowsTemplate]
            }
            return response
        case .create:
            return ComputerResponse(computers: [remote(try makeWindows(request.computer))])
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
            guard computer.kind == .windows else { throw ComputerBridgeError("Remove this computer on its server with ncomputer.") }
            guard installing[id] == nil else { throw ComputerBridgeError("Windows is still installing. Try again when it finishes.") }
            await stop(id)
            await windows?.stop(in: library.directory(for: id))
            try FileManager.default.removeItem(at: library.directory(for: id))
            secrets.delete(id)
            failed[id] = nil
            return .init()
        case .stop:
            await stop(id)
            if computer.kind == .windows { await windows?.stop(in: library.directory(for: id)) }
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
            guard let transfer = request.transferID, let path = request.path else {
                throw ComputerBridgeError("Missing broker file-transfer reference.")
            }
            let staging = try ComputerTransferFiles.staging(root: transfers, id: transfer, create: false)
            let remote = try GuestPaths.sftp(path, windows: computer.kind == .windows)
            let sftp = try await SFTPClient.open(on: run.connection)
            defer { sftp.close() }
            var response = ComputerResponse()
            response.path = path
            response.byteCount = request.operation == .fileUpload
                ? try await SFTPTransfer.upload(staging, to: remote, over: sftp)
                : try await SFTPTransfer.download(remote, to: staging, over: sftp)
            return response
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

    /// The computers clients may use: those reached over SSH, and Windows computers it runs.
    private func served() throws -> [Computer] {
        try library.load().filter { $0.kind == .ssh || ($0.kind == .windows && windows != nil) }
    }

    /// A Windows computer for whoever asked, installing in the background; it is running once installed.
    private func makeWindows(_ draft: ComputerDraft?) throws -> Computer {
        guard let draft, draft.template == Self.windowsTemplate.id, let windows else {
            throw ComputerBridgeError("This Noodle Computer does not make that kind of computer.")
        }
        if let problem = windows.unavailable() { throw ComputerBridgeError(problem) }
        var computer = Computer(name: draft.name, kind: .windows, cpuCount: min(6, max(2, ProcessInfo.processInfo.activeProcessorCount)),
                                memoryGiB: 8, diskGiB: 128)
        computer.description = draft.description
        var appearance = ComputerAppearance()
        appearance.iconSymbol = draft.symbol ?? Self.windowsTemplate.symbol
        appearance.iconColour = draft.colour ?? 0
        computer.appearance = appearance
        computer.ssh = SSHDestination(host: "127.0.0.1", port: 22, user: WindowsSetup.account, credential: .key)
        try computer.validate()
        let key = SSHKey.generate()
        let password = Self.password()
        try secrets.save(.key(key), computer.id)
        do {
            try FileManager.default.createDirectory(at: library.stagingDirectory(for: computer.id), withIntermediateDirectories: false)
            computer = try library.commit(computer)
        } catch {
            try? FileManager.default.removeItem(at: library.stagingDirectory(for: computer.id))
            secrets.delete(computer.id)
            throw error
        }
        let id = computer.id, folder = library.directory(for: id)
        // Bots sign in with the key; the password is kept, for this account alone, for Remote Desktop.
        let kept = FileManager.default.createFile(atPath: folder.appendingPathComponent("password").path, contents: Data(password.utf8),
                                                  attributes: [.posixPermissions: 0o600])
        if !kept { print("ncomputerd: could not keep the password of \(computer.name).") }
        installing[id] = "Installing…"
        Task { [weak self] in
            do {
                let port = try await windows.install(computer, in: folder, key: key, password: password) { [weak self] doing in
                    guard self?.installing[id] != nil, self?.installing[id] != doing else { return }
                    self?.installing[id] = doing
                    // Each step but a download's every percent, for whoever looks after the machine.
                    if !doing.hasSuffix("%") || doing.hasSuffix("0%") { print("ncomputerd: \(computer.name): \(doing)") }
                }
                guard let self else { return }
                var installed = try self.library.load().first { $0.id == id } ?? computer
                installed.ssh?.port = port
                guard let destination = installed.ssh else { throw ComputerBridgeError("This computer has no address.") }
                let connection = try await Self.connect(to: destination, secret: .key(key))
                installed.ssh?.hostKey = connection.hostKey
                installed.installationComplete = true
                try self.library.save(installed)
                self.adopt(connection, for: id)
                self.installing[id] = nil
                print("ncomputerd: \(computer.name): installed")
                self.notices.append(ComputerIdleNotice(computerID: id, agentID: nil, note: "\(installed.name) finished installing Windows and is running. You can use it now.", assigned: true))
            } catch {
                print("ncomputerd: \(computer.name) did not install: \(error.localizedDescription)")
                guard let self else { return }
                self.installing[id] = nil
                let current = (try? self.library.load().first { $0.id == id }) ?? computer
                self.fail(current, because: error.localizedDescription)
            }
        }
        return computer
    }

    /// A password for the computer's account, which only Remote Desktop would ask for: bots sign in with its key.
    private static func password() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        return "Nd-" + String((0..<20).map { _ in letters.randomElement()! })
    }

    /// Signs in to a computer that may still be starting, trying for up to three minutes.
    private static func connect(to destination: SSHDestination, secret: SSHSecret?) async throws -> SSHConnection {
        var last: Error = ComputerBridgeError("The computer did not answer.")
        for _ in 0..<60 {
            do { return try await SSHConnection.connect(to: destination, secret: secret, timeout: .seconds(10)) } catch {
                if error is SSHHostKeyChanged { throw error }
                last = error
                try await Task.sleep(for: .seconds(3))
            }
        }
        throw last
    }

    private func adopt(_ connection: SSHConnection, for id: UUID) {
        let run = SSHRun(connection: connection)
        runs[id] = run
        connection.closed.whenComplete { [weak self, weak run] _ in
            Task { @MainActor in
                guard let self, let run, self.runs[id] === run else { return }
                self.runs[id] = nil
                self.prune()
            }
        }
    }

    private func start(_ computer: Computer) async throws -> SSHRun {
        if let run = runs[computer.id] { return run }
        if computer.kind == .windows { return try await startWindows(computer) }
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

    /// Starts Windows, or finds it running, and signs in once it answers.
    private func startWindows(_ computer: Computer) async throws -> SSHRun {
        let id = computer.id
        if installing[id] != nil { throw ComputerBridgeError("Windows is still installing. Try again when it finishes.") }
        if let reason = failed[id] { throw ComputerBridgeError("Windows did not install: \(reason) Delete this computer and make another.") }
        guard let windows, computer.installationComplete else {
            throw ComputerBridgeError("Windows did not install. Delete this computer and make another.")
        }
        let folder = library.directory(for: id)
        let port: Int
        if let running = windows.sshPort(in: folder) { port = running } else { port = try await windows.start(computer, in: folder) }
        guard case .key(let key)? = try secrets.load(id), var destination = computer.ssh else {
            throw ComputerBridgeError("This computer's key is missing. Delete it and make another.")
        }
        destination.port = port
        let connection = try await Self.connect(to: destination, secret: .key(key))
        if let run = runs[id] { connection.close(); return run }
        adopt(connection, for: id)
        return runs[id]!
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

    private func state(of computer: Computer) -> String {
        if failed[computer.id] != nil { return "Needs attention" }
        if let doing = installing[computer.id] { return doing }
        if runs[computer.id] != nil { return "Running" }
        // Running still, as after ncomputerd restarted, until someone signs in again.
        if computer.kind == .windows, windows?.sshPort(in: library.directory(for: computer.id)) != nil { return "Running" }
        return "Stopped"
    }

    private func remote(_ computer: Computer) -> RemoteComputer {
        let appearance = computer.appearance
        let icon = appearance?.iconImage
        return RemoteComputer(id: computer.id, name: computer.name, description: computer.description, kind: computer.displayType,
                              state: state(of: computer),
                              symbol: appearance?.iconSymbol ?? computer.displaySymbol, colour: appearance?.iconColour ?? 0,
                              icon: (icon?.count ?? 0) <= 65_536 ? icon : nil, hasWebDisplay: false,
                              owner: computer.hubOwner.map { ComputerOwner(id: $0.id, name: $0.name) })
    }
}

/// What runs Windows computers: QEMU on this machine, or a stand-in in tests.
@MainActor public protocol WindowsHost: AnyObject {
    /// Why this machine cannot run Windows, or nil when it can.
    func unavailable() -> String?
    /// Installs Windows for `computer` in its `folder`, its account letting in `key`, saying what it does as it goes.
    /// Returns once Windows answers SSH, on this machine's port that it returns, and leaves it running.
    func install(_ computer: Computer, in folder: URL, key: SSHKey, password: String,
                 progress: @escaping @MainActor (String) -> Void) async throws -> Int
    /// Starts the installed Windows in `folder`; returns the port its SSH answers on.
    func start(_ computer: Computer, in folder: URL) async throws -> Int
    /// The port SSH answers on while the Windows in `folder` runs; nil when it is not running.
    func sshPort(in folder: URL) -> Int?
    /// Shuts the Windows in `folder` down, turning it off if it does not finish in time.
    func stop(in folder: URL) async
}

/// A computer while it runs: one signed-in SSH connection.
final class SSHRun {
    let connection: SSHConnection
    init(connection: SSHConnection) { self.connection = connection }
}
