// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerContainers
import ComputerCore
import ComputerService
import Foundation
import Glibc
import NIOCore
import SurfaceEncoding
import SurfaceWire

/// The computers ncomputerd keeps and serves: the administrator adds them with ncomputerctl, and clients (noodled for its
/// bots, `noodle-computer mcp` for agents) use them over the Bridge protocol. Each is a folder in `data`, as Noodle Computer
/// keeps them on a Mac, read again for every request so what ncomputerctl changes is seen at once.
///
/// This is ncomputerd's own request dispatcher. Noodle Computer's `ComputerProvider` on the Mac answers the same
/// requests; until both hosts share one dispatcher, a change to how a request is answered goes into both.
@MainActor public final class LinuxComputers {
    public let library: ComputerLibrary
    let secrets: SSHSecretStore
    /// Runs Windows computers; nil where ncomputerd makes none.
    private let windows: (any AgentHost)?
    /// Runs macOS computers; nil where ncomputerd makes none.
    private let macOS: (any AgentHost)?
    /// Runs Linux container computers; nil where ncomputerd makes none.
    private let containers: (any ContainerHost)?
    /// The computers running now, each with the connection its shells and transfers share.
    private var runs: [UUID: any ComputerRun] = [:]
    /// Live views of running computers: a Desktop's screen, or a terminal, by what they show, each with its computer.
    private var streamers: [String: (computer: UUID, streamer: SurfaceStreamer)] = [:]
    /// Computers installing now, with what they are doing.
    private var installing: [UUID: String] = [:]
    /// Computers whose installation failed, with why.
    private var failed: [UUID: String] = [:]
    /// Linux computers moving to their image's current version now, with what they are doing.
    private var updating: [UUID: String] = [:]
    /// The account ncomputerd runs as, which only its administrator uses, as with ncomputerctl.
    private let administrator = "uid:\(getuid())"
    /// What the bots a computer is assigned to are told next, once, as that it finished installing. Kept in a file
    /// until a client collects them, so a restart of ncomputerd does not lose them.
    private var notices: [ComputerIdleNotice] = [] {
        didSet { try? JSONEncoder().encode(notices).write(to: noticesFile, options: .atomic) }
    }
    private var noticesFile: URL { library.root.appendingPathComponent("notices.json") }
    let terminals = ClientTerminals()
    private var idle = ComputerIdleWatch()
    public var now: () -> Date = Date.init

    /// Where the files clients move to and from computers are staged: those they hand over on their connection, as
    /// noodled does, or that a client running as ncomputerd's own account puts there itself.
    public let transfers: URL

    /// What live views are encoded with; nil where ncomputerd shows none, as for ncomputerctl.
    private let openH264: OpenH264?

    public init(data: URL, windows: (any AgentHost)? = nil, macOS: (any AgentHost)? = nil, containers: (any ContainerHost)? = nil,
                transfers: URL? = nil, openH264: OpenH264? = nil) throws {
        library = try ComputerLibrary(root: data)
        self.openH264 = openH264
        self.transfers = transfers ?? data.appendingPathComponent("Transfers", isDirectory: true)
        try FileManager.default.createDirectory(at: self.transfers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        secrets = .files(in: data.appendingPathComponent("Secrets", isDirectory: true))
        self.windows = windows
        self.macOS = macOS
        self.containers = containers
        if let data = try? Data(contentsOf: noticesFile), let kept = try? JSONDecoder().decode([ComputerIdleNotice].self, from: data) {
            notices = kept
        }
        // Why an installation failed is kept with the computer. One that was under way when ncomputerd stopped is
        // watched still while its Windows or macOS runs; one whose system stopped too never will finish: it is marked
        // so, and its bots are told, once.
        // Windows or macOS that ran on while ncomputerd was away came up with no bot behind it.
        for computer in (try? library.load()) ?? [] where computer.installationComplete {
            if agentHost(for: computer.kind)?.isRunning(in: library.directory(for: computer.id)) == true { idle.cameUp(computer.id, at: Date()) }
        }
        // Only ncomputerd, which runs them, judges an installation under way; ncomputerctl reads the same computers
        // without a host and leaves them be.
        for computer in (try? library.load()) ?? [] where !computer.installationComplete {
            guard let host = agentHost(for: computer.kind) else { continue }
            if let reason = try? String(contentsOf: failure(of: computer.id), encoding: .utf8) {
                failed[computer.id] = reason
            } else if host.isRunning(in: library.directory(for: computer.id)) {
                let id = computer.id, folder = library.directory(for: id)
                installing[id] = "Setting up \(Self.system(computer.kind))"
                Task { [weak self] in
                    do { self?.installed(computer, agent: try await host.awaitInstallation(in: folder)) } catch {
                        self?.installing[id] = nil
                        self?.fail(computer, because: error.localizedDescription)
                    }
                }
            } else {
                fail(computer, because: "ncomputerd stopped while it installed.")
            }
        }
    }

    /// The host of a computer reached through Noodle's agent in it, Windows' or macOS's; nil for other kinds and where
    /// ncomputerd runs none of that kind. The Mac's own macOS computers have no agent yet: its ComputerProvider answers
    /// for them without one. TODO: give them this agent, over a virtio socket, so both hosts answer alike.
    private func agentHost(for kind: ComputerKind) -> (any AgentHost)? {
        switch kind {
        case .windows: windows
        case .macOS: macOS
        default: nil
        }
    }

    /// The system a computer reached through its agent runs, as its people and bots are told.
    private static func system(_ kind: ComputerKind) -> String { kind == .macOS ? "macOS" : "Windows" }

    /// A Windows or macOS computer whose agent said hello at the end of its installation: running, and its bots are told.
    private func installed(_ computer: Computer, agent: WindowsAgent) {
        let id = computer.id
        var current = (try? library.load().first { $0.id == id }) ?? computer
        current.installationComplete = true
        _ = try? library.save(current)
        adopt(AgentRun(agent: agent, macOS: computer.kind == .macOS), for: id)
        idle.cameUp(id, at: now())
        installing[id] = nil
        print("ncomputerd: \(current.name): installed")
        notices.append(ComputerIdleNotice(computerID: id, agentID: nil, note: "\(current.name) finished installing \(Self.system(computer.kind)) and is running. You can use it now.", assigned: true))
    }

    private func failure(of id: UUID) -> URL { library.directory(for: id).appendingPathComponent("failed") }

    /// Keeps why `computer` did not install, and tells the bots it is assigned to.
    private func fail(_ computer: Computer, because reason: String) {
        failed[computer.id] = reason
        try? reason.write(to: failure(of: computer.id), atomically: true, encoding: .utf8)
        notices.append(ComputerIdleNotice(computerID: computer.id, agentID: nil, note:
            "\(computer.name) could not install \(Self.system(computer.kind)): \(reason) Ask whoever made it to delete it and make another.", assigned: true))
    }

    /// The kind of computer clients make here.
    static let windowsTemplate = ComputerTemplateSummary(
        id: "windows", name: "Windows",
        description: "Windows 11 Pro, with PowerShell for bots. The first one downloads Windows from Microsoft (about 5 GB) and installs it, which takes a while.",
        symbol: "pc")

    // TODO: Apple's licence lets macOS run in up to two virtual machines on an Apple-branded computer that runs macOS.
    // A Mac running Linux is Apple's hardware, but whether it counts as running macOS is unclear; ncomputerd agrees to
    // the licence in Setup Assistant on its administrator's behalf, and keeps to two at once (QEMUMacOS).
    static let macOSTemplate = ComputerTemplateSummary(
        id: "macos", name: "macOS",
        description: "macOS, with zsh for bots. The first one downloads macOS from Apple (about 26 GB) and sets it up, which takes a while.",
        symbol: "desktopcomputer")

    /// The Linux computers clients make here: the Mac's own catalogue, its Desktop and Shell.
    static var containerTemplates: [ComputerTemplate] { ContainerRegistry.bundled.templates }

    /// What this provider does, so a client asks only for that.
    static var capabilities: ComputerCapabilities {
        var capabilities = ComputerCapabilities()
        // Its connection takes a transfer's file from a client that runs as another account.
        capabilities.features.insert(ComputerCapabilities.transferHandover)
        return capabilities
    }

    // MARK: The administrator's

    /// Adds a computer reached over SSH, once it signs in, trusting the key it answers with.
    public func addSSH(name: String, address: String, secret: SSHSecret?) async throws -> Computer {
        var destination = try SSHDestination(address: address)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard try !library.load().contains(where: { NameMatching.same($0.name, trimmed) }) else {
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

    /// The computer `typed` names, however it was typed, or by its ID, as Noodle Computer's other tools find one.
    public func named(_ typed: String) throws -> Computer {
        let matches = NameMatching.matches(try library.load(), named: typed, id: \.id, name: \.name)
        guard matches.count < 2 else { throw ComputerError("Several computers are named \(typed); name it by its ID, from ncomputerctl list.") }
        guard let computer = matches.first else { throw ComputerError("There is no computer named \(typed).") }
        return computer
    }

    /// Removes a computer, by name or ID, with its sign-in. One that is running stops first.
    public func remove(named name: String) async throws {
        let computer = try named(name)
        await stop(computer.id)
        try FileManager.default.removeItem(at: library.directory(for: computer.id))
        secrets.delete(computer.id)
    }

    // MARK: Clients'

    /// Answers a client, with what went wrong as the answer's error.
    public func respond(_ request: ComputerRequest, peer: String) async -> ComputerResponse {
        do { return try await handle(request, peer: peer) } catch { return ComputerResponse(error: error.localizedDescription) }
    }

    /// Answers a person opening a live view, on `socket`, which carries the view once the answer is written.
    public func surface(_ request: ComputerRequest, peer: String, socket: SurfaceSocket) async -> ComputerResponse {
        do { return try await handle(request, peer: peer, socket: socket) } catch { return ComputerResponse(error: error.localizedDescription) }
    }

    /// Answers a client. `peer` names the account that asked, as the connection's check named it.
    public func handle(_ request: ComputerRequest, peer: String, socket: SurfaceSocket? = nil) async throws -> ComputerResponse {
        let owner = peer + ":" + (request.agentID?.uuidString ?? "human")
        // A computer ncomputerctl removed while it ran is let go.
        let current = Set(try served().map(\.id))
        for (id, run) in runs where !current.contains(id) {
            runs[id] = nil
            endLiveViews(of: id)
            run.close()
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
                guard let computer = try? served().first(where: { $0.id == id }), state(of: computer) == "Running" else { return nil }
                return .init(name: computer.name, watched: isWatched(id))
            }
            notices = []
            return response
        case .templates:
            var response = ComputerResponse()
            // What this machine can run; why not, when it can run none.
            var problems: [String] = []
            var templates: [ComputerTemplateSummary] = []
            for (host, template) in [(windows, Self.windowsTemplate), (macOS, Self.macOSTemplate)] {
                guard let host else { continue }
                if let problem = host.unavailable() { problems.append(problem) } else { templates.append(template) }
            }
            if let containers {
                if let problem = containers.unavailable() { problems.append(problem) } else {
                    templates += Self.containerTemplates.map {
                        ComputerTemplateSummary(id: $0.id, name: $0.name, description: $0.description, symbol: $0.symbol)
                    }
                }
            }
            if templates.isEmpty, let problem = problems.first { throw ComputerBridgeError(problem) }
            response.templates = templates
            return response
        case .create:
            if [Self.windowsTemplate.id, Self.macOSTemplate.id].contains(request.computer?.template) {
                return ComputerResponse(computers: [remote(try makeAgentComputer(request.computer))])
            }
            return ComputerResponse(computers: [remote(try await makeContainer(request.computer))])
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
            if draft.changesResources {
                // Only here for now: on a Mac a person changes them in Noodle Computer's window, and clients cannot (#404).
                guard peer == administrator else {
                    throw ComputerBridgeError("Only ncomputerd's administrator changes a computer's resources, with ncomputerctl set.")
                }
                try await applyResources(draft, to: &computer)
            }
            computer.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            // What the edit leaves out stays as it is.
            if let description = draft.description { computer.description = description }
            var appearance = computer.appearance ?? ComputerAppearance()
            if let symbol = draft.symbol { appearance.iconSymbol = symbol }
            if let colour = draft.colour { appearance.iconColour = colour }
            computer.appearance = appearance
            try computer.validate()
            return ComputerResponse(computers: [remote(try library.save(computer))])
        case .delete:
            // Clients make Windows, macOS and container computers, so they delete them too.
            guard [.windows, .macOS, .container].contains(computer.kind) else {
                throw ComputerBridgeError("Remove this computer on its server with ncomputerctl.")
            }
            guard installing[id] == nil else { throw ComputerBridgeError("\(Self.system(computer.kind)) is still installing. Try again when it finishes.") }
            guard updating[id] == nil else { throw ComputerBridgeError("This computer is updating its image. Try again when it finishes.") }
            await stop(id)
            await agentHost(for: computer.kind)?.stop(in: library.directory(for: id))
            try FileManager.default.removeItem(at: library.directory(for: id))
            secrets.delete(id)
            failed[id] = nil
            return .init()
        case .stop:
            // A person using the computer live keeps it running until they close the view.
            if isWatched(id) { throw ComputerBridgeError("A person is using this computer right now. Try again when they're done.") }
            await stop(id)
            await agentHost(for: computer.kind)?.stop(in: library.directory(for: id))
            idle.stopped(id)
            return ComputerResponse(computers: [remote(computer)])
        case .revoke:
            await terminals.revoke(owner: owner, on: id)
            return .init()
        case .updateImage:
            // Only here for now. Noodle Computer on a Mac updates an image when a person presses Update in its window,
            // and offers clients no way to ask (#400).
            guard peer == administrator else {
                throw ComputerBridgeError("Only ncomputerd's administrator updates a computer's image, with ncomputerctl update.")
            }
            var response = ComputerResponse()
            response.message = try await updateImage(computer)
            response.computers = [remote(computer)]
            return response
        case .start:
            _ = try await start(computer)
            if agentStarts { idle.started(id, caller: peer, agentID: request.agentID, at: now()) }
            return .init()
        case .surfaceStream:
            guard let socket else { throw ComputerBridgeError("A live view needs a connection of its own.") }
            // A person opening a stopped computer wakes it, as a bot starting it does.
            let run = try await start(computer)
            try await surface(of: computer, run: run, owner: owner, request: request).attach(socket)
            return .init()
        case .terminalStream:
            guard let socket else { throw ComputerBridgeError("A terminal needs a connection of its own.") }
            let run = try await start(computer)
            let shell = try await run.openShell()
            if let columns = request.columns, let rows = request.rows { try? await shell.resize(columns: columns, rows: rows) }
            Task { await TerminalStream.relay(shell, over: socket) }
            return .init()
        default:
            break
        }

        // Windows or macOS that ran on while ncomputerd restarted is running: reach its agent again, as start would.
        if runs[id] == nil, agentHost(for: computer.kind)?.isRunning(in: library.directory(for: id)) == true {
            _ = try await start(computer)
        }
        guard let run = runs[id] else {
            throw ComputerBridgeError("Computer is stopped. Start it first, as with computer start --computer \(id.uuidString).")
        }
        // A person using the computer live has it to themselves until they close the view: bots wait, while the person
        // may still move and browse their files.
        if request.agentID != nil, isWatched(id), [.terminalOpen, .terminalWrite, .terminalResize, .fileUpload, .fileDownload].contains(request.operation) {
            throw ComputerBridgeError("A person is using this computer right now. Try again when they're done.")
        }
        if request.operation.isFileTransfer {
            guard let transfer = request.transferID, let asked = request.path else {
                throw ComputerBridgeError("Missing broker file-transfer reference.")
            }
            let staging = try ComputerTransferFiles.staging(root: transfers, id: transfer, create: false)
            // ~ is the computer's home, which only the computer knows.
            let path = asked == "~" || asked.hasPrefix("~/") ? try await run.home() + asked.dropFirst() : asked
            var response = ComputerResponse()
            response.path = path
            response.byteCount = request.operation == .fileUpload
                ? try await run.upload(staging, to: path)
                : try await run.download(path, to: staging)
            return response
        }
        // A person browsing the computer's files, as the Mac's Noodle Computer answers it through Files' service.
        if request.operation == .fileList || request.operation == .fileChange {
            guard let asked = request.path else { throw ComputerBridgeError("Specify a folder.") }
            let home = asked.hasPrefix("~") || request.destination?.hasPrefix("~") == true ? try await run.home() : ""
            func resolved(_ path: String) -> String { path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path }
            var response = ComputerResponse()
            if request.operation == .fileList {
                response.files = RemoteFile.ordered(try await run.list(resolved(asked)))
                response.path = resolved(asked)
            } else {
                try await run.change(request.change ?? "", path: resolved(asked), destination: request.destination.map(resolved), version: request.fileVersion)
            }
            return response
        }
        switch request.operation {
        case .terminalOpen:
            await terminals.sweep(at: now(), watched: { [weak self] in self?.isWatched($0) ?? false })
            try terminals.checkRoom(on: id)
            let shell = try await run.openShell()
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
            // The card of a computer with a screen, a Desktop, Windows or macOS, shows it, as on the Mac, unless a
            // terminal is asked for.
            let screen = agentHost(for: computer.kind)?.screen(in: library.directory(for: id))
            if run.surface != nil || screen != nil, (request.view ?? (request.terminalID != nil ? "terminal" : "web")) == "web" {
                var response = ComputerResponse()
                if let screen { response.previewImage = await PreviewPicture.capture { try await screen.capture() } }
                else if let surface = run.surface { response.previewImage = await PreviewPicture.capture { try await surface.frame() } }
                response.computerID = id
                response.view = "web"
                return response
            }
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
        await terminals.sweep(at: now(), watched: { [weak self] in self?.isWatched($0) ?? false })
    }

    // MARK: Running

    // MARK: Resources

    /// What a stopped computer runs with, as Noodle Computer changes it on the Mac: within this machine, a Windows
    /// disk only growing, a Linux computer's keeping its size. It takes effect at the next start.
    private func applyResources(_ draft: ComputerDraft, to computer: inout Computer) async throws {
        let id = computer.id, folder = library.directory(for: id)
        guard [.container, .windows, .macOS].contains(computer.kind) else {
            throw ComputerBridgeError("This computer's resources are its own; ncomputerd does not set them.")
        }
        let running = runs[id] != nil || agentHost(for: computer.kind)?.isRunning(in: folder) == true
        guard !running, installing[id] == nil, updating[id] == nil else {
            throw ComputerBridgeError("Stop the computer before changing its resources.")
        }
        if let cpus = draft.cpus { computer.cpuCount = cpus }
        if let memory = draft.memoryGiB { computer.memoryGiB = memory }
        if let network = draft.networkEnabled { computer.networkEnabled = network }
        guard computer.cpuCount <= ProcessInfo.processInfo.activeProcessorCount,
              UInt64(computer.memoryGiB) * 1_073_741_824 <= ProcessInfo.processInfo.physicalMemory else {
            throw ComputerBridgeError("The requested CPU or memory allocation exceeds this machine’s limits.")
        }
        try computer.validate()
        if let disk = draft.diskGiB, disk != computer.diskGiB {
            guard disk > computer.diskGiB else { throw ComputerBridgeError("A computer’s disk capacity cannot shrink.") }
            computer.diskGiB = disk
            try computer.validate()
            // Grown while stopped; Windows takes the space into C: when it starts, a Linux computer has it at once.
            // The Mac grows Windows' only, so far (#404). macOS would need its APFS container resized inside it.
            if computer.kind == .windows, let windows {
                try await windows.growDisk(in: folder, to: disk)
            } else if computer.kind == .container, let containers {
                try await containers.growDisk(computer, in: folder, to: disk)
            } else {
                throw ComputerBridgeError("This computer’s disk capacity cannot change.")
            }
        }
    }

    // MARK: Image updates

    /// Where a Linux computer is marked as having a newer image, beside its disks, so ncomputerctl lists it too.
    private func updateMark(of id: UUID) -> URL { library.directory(for: id).appendingPathComponent("image-update-available") }

    /// Whether a newer image was found for the Linux computer `id` and it has not moved to it yet.
    public func imageUpdateAvailable(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: updateMark(of: id).path) }

    /// Marks the Linux computers whose registry has a newer image, as Noodle Computer checks on the Mac. One that
    /// cannot be checked now keeps its mark.
    public func checkImageUpdates() async {
        guard let containers else { return }
        for computer in (try? served()) ?? [] where computer.kind == .container && updating[computer.id] == nil {
            do {
                if try await containers.isCurrent(computer, in: library.directory(for: computer.id)) {
                    try? FileManager.default.removeItem(at: updateMark(of: computer.id))
                } else if !imageUpdateAvailable(computer.id) {
                    _ = FileManager.default.createFile(atPath: updateMark(of: computer.id).path, contents: nil)
                    print("ncomputerd: \(computer.name): a newer image is out; ncomputerctl update takes it")
                }
            } catch {
                print("ncomputerd: \(computer.name): cannot check for a newer image: \(error.localizedDescription)")
            }
        }
    }

    /// Moves a Linux computer to its image's current version as the Mac's Update does: stopped meanwhile, then
    /// running again if it ran. What happened, for whoever asked; a failure leaves the computer as it was.
    private func updateImage(_ computer: Computer) async throws -> String {
        let id = computer.id
        guard computer.kind == .container, let containers else { throw ComputerBridgeError("Only Linux computers' images update.") }
        guard updating[id] == nil else { throw ComputerBridgeError("This computer is updating its image already.") }
        updating[id] = "Checking for a new image…"
        defer { updating[id] = nil }
        // One already current is left as it is, running or not; when the registry cannot say, the update finds out.
        if (try? await containers.isCurrent(computer, in: library.directory(for: id))) == true {
            try? FileManager.default.removeItem(at: updateMark(of: id))
            return "The computer image is already up to date."
        }
        let wasRunning = runs[id] != nil
        await stop(id)
        let outcome: ImageUpdate
        do {
            outcome = try await containers.updateImage(computer, in: library.directory(for: id)) { [weak self] doing in
                guard self?.updating[id] != nil, self?.updating[id] != doing else { return }
                self?.updating[id] = doing
                if !doing.hasSuffix("%") || doing.hasSuffix("0%") { print("ncomputerd: \(computer.name): \(doing)") }
            }
        } catch {
            updating[id] = nil
            if wasRunning { _ = try? await start(computer) }
            throw ComputerBridgeError("The image could not be updated. The computer is unchanged.\n\n\(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: updateMark(of: id))
        updating[id] = nil
        if wasRunning { _ = try await start(computer) }
        print("ncomputerd: \(computer.name): \(outcome)")
        switch outcome {
        case .alreadyCurrent: return "The computer image is already up to date."
        case .updated: return "The computer image is up to date."
        case .movedSystem:
            return "The computer image is up to date. It runs on another system now, so only home folders and /workspace were kept; install again any programs you added."
        }
    }

    /// The computers clients may use: those reached over SSH, and the Windows, macOS and container computers it runs.
    private func served() throws -> [Computer] {
        try library.load().filter { $0.kind == .ssh || agentHost(for: $0.kind) != nil || ($0.kind == .container && containers != nil) }
    }

    /// A Linux computer from the Mac's catalogue for whoever asked, listed once its image is downloaded and its disks
    /// made, as Noodle Computer makes them for its clients.
    private func makeContainer(_ draft: ComputerDraft?) async throws -> Computer {
        guard let draft, let template = Self.containerTemplates.first(where: { $0.id == draft.template }), let containers else {
            throw ComputerBridgeError("This Noodle Computer does not make that kind of computer.")
        }
        if let problem = containers.unavailable() { throw ComputerBridgeError(problem) }
        var computer = template.makeComputer(name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines))
        computer.description = draft.description
        var appearance = ComputerAppearance()
        appearance.iconSymbol = draft.symbol ?? template.symbol
        appearance.iconColour = draft.colour ?? 0
        computer.appearance = appearance
        try computer.validate()
        let staging = library.stagingDirectory(for: computer.id)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            var said = ""
            try await containers.prepare(computer, in: staging) { doing in
                // Each step but a download's every percent, as for Windows.
                guard doing != said, !doing.hasSuffix("%") || doing.hasSuffix("0%") else { return }
                said = doing
                print("ncomputerd: \(computer.name): \(doing)")
            }
            computer.installationComplete = true
            return try library.commit(computer)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// A Windows or macOS computer for whoever asked, installing in the background; it is running once installed.
    private func makeAgentComputer(_ draft: ComputerDraft?) throws -> Computer {
        let kind: ComputerKind = draft?.template == Self.macOSTemplate.id ? .macOS : .windows
        let template = kind == .macOS ? Self.macOSTemplate : Self.windowsTemplate
        guard let draft, let host = agentHost(for: kind) else {
            throw ComputerBridgeError("This Noodle Computer does not make that kind of computer.")
        }
        if let problem = host.unavailable() { throw ComputerBridgeError(problem) }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        // A Mac's disk is its base's size, which its thin disk keeps.
        var computer = kind == .macOS
            ? Computer(name: draft.name, kind: .macOS, cpuCount: min(4, max(2, cores)), memoryGiB: 6, diskGiB: MacOSBase.diskGiB)
            : Computer(name: draft.name, kind: .windows, cpuCount: min(6, max(2, cores)), memoryGiB: Computer.defaultWindowsMemoryGiB(), diskGiB: 128)
        computer.description = draft.description
        var appearance = ComputerAppearance()
        appearance.iconSymbol = draft.symbol ?? template.symbol
        appearance.iconColour = draft.colour ?? 0
        computer.appearance = appearance
        try computer.validate()
        do {
            try FileManager.default.createDirectory(at: library.stagingDirectory(for: computer.id), withIntermediateDirectories: false)
            computer = try library.commit(computer)
        } catch {
            try? FileManager.default.removeItem(at: library.stagingDirectory(for: computer.id))
            throw error
        }
        let id = computer.id, folder = library.directory(for: id)
        installing[id] = "Installing…"
        Task { [weak self] in
            do {
                let agent = try await host.install(computer, in: folder) { [weak self] doing in
                    guard self?.installing[id] != nil, self?.installing[id] != doing else { return }
                    self?.installing[id] = doing
                    // Each step but a download's every percent, for whoever looks after the machine.
                    if !doing.hasSuffix("%") || doing.hasSuffix("0%") { print("ncomputerd: \(computer.name): \(doing)") }
                }
                self?.installed(computer, agent: agent)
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

    private func adopt(_ run: any ComputerRun, for id: UUID) {
        runs[id] = run
        if let run = run as? AgentRun, !updateAgentIfOlder(run, of: id), !run.macOS {
            let agent = run.agent
            // As on the Mac, each time Windows starts: C: takes any space after it, as after its disk grew.
            Task {
                if let said = await WindowsGuestAgent.extendSystemDrive(run: { try await agent.run($0) }) { print("ncomputerd: \(said)") }
            }
        }
        run.onEnd = { [weak self, weak run] in
            Task { @MainActor in
                guard let self, let run, self.runs[id] === run else { return }
                self.runs[id] = nil
                self.endLiveViews(of: id)
                self.prune()
            }
        }
    }

    private func start(_ computer: Computer) async throws -> any ComputerRun {
        if let run = runs[computer.id] { return run }
        if agentHost(for: computer.kind) != nil { return try await startAgentComputer(computer) }
        if computer.kind == .container {
            guard let containers else { throw ComputerBridgeError("This Noodle Computer does not run Linux computers.") }
            guard updating[computer.id] == nil else { throw ComputerBridgeError("This computer is updating its image. Try again when it finishes.") }
            let run = try await containers.start(computer, in: library.directory(for: computer.id))
            if let running = runs[computer.id] {
                // Another request started it meanwhile.
                run.close()
                return running
            }
            adopt(run, for: computer.id)
            return run
        }
        guard let destination = computer.ssh else { throw ComputerBridgeError("This computer has no address.") }
        let secret = destination.credential == nil ? nil : try secrets.load(computer.id)
        if destination.credential != nil, secret == nil {
            throw ComputerBridgeError("This computer's sign-in is missing. Add it again with ncomputerctl.")
        }
        let connection = try await SSHConnection.connect(to: destination, secret: secret)
        if let run = runs[computer.id] {
            // Another request started it meanwhile.
            connection.close()
            return run
        }
        adopt(SSHRun(connection: connection), for: computer.id)
        return runs[computer.id]!
    }

    /// Starts Windows or macOS, or finds it running, and reaches its agent once it says hello.
    private func startAgentComputer(_ computer: Computer) async throws -> any ComputerRun {
        let id = computer.id, system = Self.system(computer.kind)
        if installing[id] != nil { throw ComputerBridgeError("\(system) is still installing. Try again when it finishes.") }
        if let reason = failed[id] { throw ComputerBridgeError("\(system) did not install: \(reason) Delete this computer and make another.") }
        guard let host = agentHost(for: computer.kind), computer.installationComplete else {
            throw ComputerBridgeError("\(system) did not install. Delete this computer and make another.")
        }
        let folder = library.directory(for: id)
        let agent = host.isRunning(in: folder) ? try await host.connect(in: folder) : try await host.start(computer, in: folder)
        if let run = runs[id] { return run }
        adopt(AgentRun(agent: agent, macOS: computer.kind == .macOS), for: id)
        return runs[id]!
    }

    /// What a person watching a running computer sees: its screen if it has one, else the terminal its card shows,
    /// another of the bot's, or a new one, as on the Mac. A terminal does not outlive a restart.
    private func surface(of computer: Computer, run: any ComputerRun, owner: String, request: ComputerRequest) async throws -> SurfaceStreamer {
        guard let openH264 else { throw ComputerBridgeError("This program shows no live views.") }
        try await openH264.ready()
        let id = computer.id
        if let host = agentHost(for: computer.kind) {
            // Its screen, from the machine's display; Noodle Computer on a Mac shows it only in its own window.
            guard let screen = host.screen(in: library.directory(for: id)) else {
                throw ComputerBridgeError("\(computer.kind == .macOS ? "macOS's" : "Windows'") screen cannot be shown. Try again in a minute.")
            }
            return streamer("screen:\(id)", computer: id) {
                SurfaceStreamer(capture: { try await screen.capture() }, apply: { try await screen.apply($0) })
            }
        }
        if computer.hasDesktop {
            guard let surface = run.surface else { throw ComputerBridgeError("The desktop is still starting. Try again in a minute.") }
            return streamer("desktop:\(id)", computer: id) { SurfaceStreamer(surface: surface) }
        }
        let open = terminals.open(of: owner, on: id)
        let shown: UUID
        if let named = request.terminalID, open[named] != nil { shown = named }
        else if let other = open.max(by: { $0.value.touched < $1.value.touched })?.key { shown = other }
        else {
            try terminals.checkRoom(on: id)
            let shell = try await run.openShell()
            guard runs[id] === run else {
                await shell.close()
                throw ComputerBridgeError("The computer stopped while opening its terminal.")
            }
            shown = terminals.add(shell, computer: id, owner: owner, person: request.agentID == nil, run: run, at: now())
        }
        let (_, terminal) = try terminals.owned(shown, by: owner, on: id, run: run)
        return streamer("terminal:\(shown)", computer: id) {
            let last = LastOutput()
            return SurfaceStreamer(capture: { [weak terminal] in
                guard let shell = terminal?.shell else { return nil }
                let output = (try? await shell.recent(16_000))?.data ?? Data()
                var frame = TerminalPicture.draw(output)
                frame.changed = output != last.data
                last.data = output
                return frame
            }, points: TerminalPicture.points, apply: { [weak terminal] input in
                guard let terminal, !terminal.shell.exited, let bytes = TerminalSurface.bytes(for: input) else { return }
                terminal.touched = Date()
                try await terminal.shell.write(bytes)
            })
        }
    }

    /// Windows and macOS computers whose agent was sent a newer one since ncomputerd started.
    private var agentsUpdated: Set<UUID> = []

    /// Replaces an agent older than the one ncomputerd brings, as Noodle Computer does on the Mac, at most once a run
    /// for each computer, so one that does not build is not sent again and again. The new agent says hello on its own.
    /// Whether it sent one.
    @discardableResult private func updateAgentIfOlder(_ run: AgentRun, of id: UUID) -> Bool {
        let agent = run.agent, kind: ComputerKind = run.macOS ? .macOS : .windows
        guard let host = agentHost(for: kind), let bundled = host.agentVersion, let running = agent.hello?.agent, running != bundled,
              agentsUpdated.insert(id).inserted else { return false }
        print("ncomputerd: updating a \(Self.system(kind)) computer's agent from \(running) to \(bundled)")
        Task { do { try await host.updateAgent(agent) } catch { print("ncomputerd: the agent update did not go: \(error.localizedDescription)") } }
        return true
    }

    /// Whether a person is watching computer `id` live, which keeps bots off it.
    private func isWatched(_ id: UUID) -> Bool { streamers.values.contains { $0.computer == id && $0.streamer.isWatched } }

    private func streamer(_ key: String, computer: UUID, make: () -> SurfaceStreamer) -> SurfaceStreamer {
        if let existing = streamers[key] { return existing.streamer }
        let streamer = make()
        streamers[key] = (computer, streamer)
        return streamer
    }

    private func endLiveViews(of computer: UUID) {
        for (key, entry) in streamers where entry.computer == computer {
            entry.streamer.stop()
            streamers[key] = nil
        }
    }

    private func stop(_ id: UUID) async {
        endLiveViews(of: id)
        guard let run = runs.removeValue(forKey: id) else { return }
        prune()
        run.close()
    }

    /// Forgets shells whose computer stopped or started again.
    private func prune() {
        terminals.prune { [runs] terminal in runs[terminal.computerID] === terminal.run }
    }

    private func state(of computer: Computer) -> String {
        if failed[computer.id] != nil { return "Needs attention" }
        if let doing = updating[computer.id] { return doing }
        if let doing = installing[computer.id] { return doing }
        if runs[computer.id] != nil { return "Running" }
        // Running still, as after ncomputerd restarted, until someone signs in again.
        if agentHost(for: computer.kind)?.isRunning(in: library.directory(for: computer.id)) == true { return "Running" }
        return "Stopped"
    }

    private func remote(_ computer: Computer) -> RemoteComputer {
        let appearance = computer.appearance
        let icon = appearance?.iconImage
        return RemoteComputer(id: computer.id, name: computer.name, description: computer.description, kind: computer.displayType,
                              state: state(of: computer),
                              symbol: appearance?.iconSymbol ?? computer.displaySymbol, colour: appearance?.iconColour ?? 0,
                              icon: (icon?.count ?? 0) <= 65_536 ? icon : nil, hasWebDisplay: computer.hasDesktop,
                              owner: computer.hubOwner.map { ComputerOwner(id: $0.id, name: $0.name) })
    }
}

/// What runs Windows or macOS computers, each reached through Noodle's agent in it: QEMU on this machine, or a
/// stand-in in tests. Its words are Windows', for the first it ran; macOS's host means the same of macOS.
@MainActor public protocol AgentHost: AnyObject {
    /// Why this machine cannot run Windows, or nil when it can.
    func unavailable() -> String?
    /// Installs Windows for `computer` in its `folder`, saying what it does as it goes. Returns once Noodle Computer's
    /// agent in it said hello, and leaves it running.
    func install(_ computer: Computer, in folder: URL,
                 progress: @escaping @MainActor (String) -> Void) async throws -> WindowsAgent
    /// Waits for an installation already under way in `folder`, as when ncomputerd restarted during it, until its
    /// agent says hello.
    func awaitInstallation(in folder: URL) async throws -> WindowsAgent
    /// Starts the installed Windows in `folder`; returns its agent once it said hello.
    func start(_ computer: Computer, in folder: URL) async throws -> WindowsAgent
    /// Whether the Windows in `folder` runs, as after ncomputerd restarted.
    func isRunning(in folder: URL) -> Bool
    /// The agent of the Windows running in `folder`, once it says hello again.
    func connect(in folder: URL) async throws -> WindowsAgent
    /// Shuts the Windows in `folder` down, turning it off if it does not finish in time.
    func stop(in folder: URL) async
    /// The screen of the Windows running in `folder`, with its keyboard and mouse, or nil when it cannot be shown.
    func screen(in folder: URL) -> (any MachineScreen)?
    /// Grows the stopped Windows' disk in `folder` to `gibibytes`; Windows takes the space when it next starts.
    func growDisk(in folder: URL, to gibibytes: Int) async throws
    /// The version of Noodle Computer's agent this host puts in Windows, when it knows it.
    var agentVersion: String? { get }
    /// Sends `agent`'s Windows this host's agent and has it put in place of the running one, which ends; the new
    /// one says hello once it runs.
    func updateAgent(_ agent: WindowsAgent) async throws
}

/// A Windows or macOS computer's screen as its machine shows it, and its keyboard and mouse.
@MainActor public protocol MachineScreen: AnyObject {
    func capture() async throws -> DesktopSurfaceConnection.Frame?
    func apply(_ input: SurfaceInput) async throws
}

/// What updating a Linux computer's image did.
public enum ImageUpdate: Sendable, CustomStringConvertible {
    case alreadyCurrent
    /// Moved to the image's current version, keeping the computer's writable layer.
    case updated
    /// Moved to a version on another system, keeping only home folders and /workspace.
    case movedSystem

    public var description: String {
        switch self {
        case .alreadyCurrent: "its image is current"
        case .updated: "updated its image"
        case .movedSystem: "updated its image, to another system"
        }
    }
}

/// What runs Linux container computers: Cloud Hypervisor on this machine, or a stand-in in tests.
@MainActor public protocol ContainerHost: AnyObject {
    /// Why this machine cannot run them, or nil when it can.
    func unavailable() -> String?
    /// Downloads `computer`'s image and makes its disks in `folder`, saying what it does as it goes.
    func prepare(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws
    /// Starts the computer whose disks are in `folder`; returns once its shells can open.
    func start(_ computer: Computer, in folder: URL) async throws -> any ComputerRun
    /// Whether `computer`'s disks in `folder` are of its image's current version, as its registry says.
    func isCurrent(_ computer: Computer, in folder: URL) async throws -> Bool
    /// Moves the stopped `computer`'s disks in `folder` to its image's current version, keeping people's files, once
    /// a computer started from them works, as Noodle Computer's Update does on the Mac; saying what it does as it goes.
    func updateImage(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws -> ImageUpdate
    /// Grows the stopped `computer`'s writable disk in `folder` to `gibibytes`, with its file system.
    func growDisk(_ computer: Computer, in folder: URL, to gibibytes: Int) async throws
}

/// A computer while it runs: what its shells and transfers go through.
@MainActor public protocol ComputerRun: AnyObject {
    /// Runs once, when it ends by itself, as when the connection closed.
    var onEnd: (() -> Void)? { get set }
    func openShell() async throws -> any ComputerShell
    /// Puts the client's staged file at `path`, never replacing what is there; returns the bytes moved.
    func upload(_ staging: URL, to path: String) async throws -> Int64
    /// Fetches the file at `path` into the staging file the client waits on; returns its size.
    func download(_ path: String, to staging: URL) async throws -> Int64
    /// Its user's home folder, a full path as transfers take it (`/C/Users/agent` on Windows).
    func home() async throws -> String
    /// A folder's entries, for a person browsing it, as Files lists it on the Mac.
    func list(_ path: String) async throws -> [RemoteFile]
    /// Makes a folder, renames or moves, removes, or copies a file at its listed version, by `fileChange`'s names.
    func change(_ operation: String, path: String, destination: String?, version: String?) async throws
    func close()
    /// A Desktop's screen, once it shows.
    var surface: DesktopSurfaceConnection? { get }
}

extension ComputerRun {
    public var surface: DesktopSurfaceConnection? { nil }
}

/// A computer reached over SSH: one signed-in connection, shells on its own channels and files over SFTP.
final class SSHRun: ComputerRun {
    /// The login's home, where SFTP starts.
    func home() async throws -> String {
        let sftp = try await SFTPClient.open(on: connection)
        defer { sftp.close() }
        return try await sftp.realpath(".")
    }
    let connection: SSHConnection
    var onEnd: (() -> Void)?

    init(connection: SSHConnection) {
        self.connection = connection
        connection.closed.whenComplete { [weak self] _ in Task { @MainActor in self?.onEnd?() } }
    }

    func openShell() async throws -> any ComputerShell { try await SSHClientShell.open(on: connection) }

    func upload(_ staging: URL, to path: String) async throws -> Int64 {
        let sftp = try await SFTPClient.open(on: connection)
        defer { sftp.close() }
        return try await SFTPTransfer.upload(staging, to: try GuestPaths.sftp(path, windows: false), over: sftp)
    }

    func download(_ path: String, to staging: URL) async throws -> Int64 {
        let sftp = try await SFTPClient.open(on: connection)
        defer { sftp.close() }
        return try await SFTPTransfer.download(try GuestPaths.sftp(path, windows: false), to: staging, over: sftp)
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        let sftp = try await SFTPClient.open(on: connection)
        defer { sftp.close() }
        return try await SFTPFiles.list(try GuestPaths.sftp(path, windows: false), over: sftp)
    }

    func change(_ operation: String, path: String, destination: String?, version: String?) async throws {
        let sftp = try await SFTPClient.open(on: connection)
        defer { sftp.close() }
        try await SFTPFiles.change(operation, path: try GuestPaths.sftp(path, windows: false),
                                   destination: try destination.map { try GuestPaths.sftp($0, windows: false) }, version: version, over: sftp)
    }

    func close() { connection.close() }
}

/// A Windows or macOS computer reached through Noodle's agent in it, with the same shells and file transfers as the
/// Mac's Windows computers. macOS's agent speaks Windows' frames; its paths and shell are macOS's own.
final class AgentRun: ComputerRun {
    /// The account's home, as the agent said it: C:\Users\agent as /C/Users/agent, and macOS's as it is.
    func home() async throws -> String {
        guard let home = agent.hello?.home else { throw ComputerBridgeError("\(system) is still starting. Try again in a minute.") }
        if macOS { return home }
        guard home.count >= 2, home.dropFirst().first == ":" else {
            throw ComputerBridgeError("Windows is still starting. Try again in a minute.")
        }
        return "/" + home.prefix(1).uppercased() + home.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
    }
    let agent: WindowsAgent
    let macOS: Bool
    var onEnd: (() -> Void)?
    private var system: String { macOS ? "macOS" : "Windows" }

    init(agent: WindowsAgent, macOS: Bool = false) {
        self.agent = agent
        self.macOS = macOS
        agent.onClose = { [weak self] in Task { @MainActor in self?.onEnd?() } }
    }

    func openShell() async throws -> any ComputerShell {
        guard agent.hello != nil else { throw ComputerBridgeError("\(system) is still starting. Try again in a minute.") }
        // The account's login zsh, as Terminal opens it.
        return WindowsAgentShell(agent: agent, current: { [weak self] in self?.agent },
                                 command: macOS ? "exec /bin/zsh -l" : "powershell.exe -NoLogo")
    }

    /// A path on the computer as its agent takes it.
    private func guestPath(_ path: String) throws -> String {
        macOS ? try GuestPaths.sftp(path, windows: false) : try GuestPaths.windows(path)
    }

    func upload(_ staging: URL, to path: String) async throws -> Int64 {
        let fd = try ComputerTransferFiles.openSource(staging)
        let size = try ComputerTransferFiles.size(fd)
        Glibc.close(fd)
        guard size <= ComputerTransferFiles.limit else { throw ComputerBridgeError("Files up to 8 GB move this way.") }
        let handle = try FileHandle(forReadingFrom: staging)
        defer { try? handle.close() }
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            while true {
                guard let data = try? handle.read(upToCount: 1 << 16), !data.isEmpty else { continuation.finish(); return }
                continuation.yield(data)
            }
        }
        return try await agent.write(try guestPath(path), from: chunks, expected: size)
    }

    func download(_ path: String, to staging: URL) async throws -> Int64 {
        let target = try guestPath(path)
        let item = try await agent.item(at: target)
        guard item.kind == "file", item.size >= 0, item.size <= ComputerTransferFiles.limit else {
            throw ComputerBridgeError("Only regular files up to 8 GB can be downloaded.")
        }
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ComputerBridgeError("Cannot stage the download.") }
        defer { Glibc.close(fd) }
        var written: Int64 = 0
        try await agent.read(target, version: item.version) { data in
            guard data.withUnsafeBytes({ Glibc.write(fd, $0.baseAddress, data.count) }) == data.count else {
                throw ComputerBridgeError("Cannot stage the download.")
            }
            written += Int64(data.count)
        }
        guard written == item.size else { throw ComputerBridgeError("The file changed while it downloaded.") }
        return written
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        try await agent.list(try guestPath(path)).map {
            RemoteFile(name: $0.name, kind: $0.kind, size: $0.size, modified: $0.modified, version: $0.version)
        }
    }

    func change(_ operation: String, path: String, destination: String?, version: String?) async throws {
        try await agent.change(operation, path: try guestPath(path), destination: try destination.map(guestPath), version: version)
    }

    func close() { agent.disconnected("The computer stopped.") }
}

/// What a terminal's live view last drew, so an unchanged terminal is not drawn and sent again.
private final class LastOutput {
    var data: Data?
}
