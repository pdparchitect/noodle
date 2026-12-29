// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Combine
import ComputerBridge
import ComputerCore
import ComputerService
import Containerization
import Darwin
import Foundation
import LocalMacCore

/// How an app outside Noodle is named as a peer, so it counts as an agent like a bot.
public enum ComputerExternalPeer {
    public static func peer(_ caller: UUID) -> String { "external:" + caller.uuidString.lowercased() }
    public static func isPeer(_ peer: String) -> Bool { peer.hasPrefix("external:") }
}

@MainActor public final class ComputerProvider {
    private weak var store: ComputerStore?
    private var server: ComputerConnectionServer?
    /// Clients' shells on every computer, by ID.
    /// Clients' shells, by the rules ncomputerd keeps its own by.
    private let terminals = ClientTerminals()
    /// Where a person watching remotely types and clicks, one per desktop view.
    /// Live views of displays and terminals. While one is watched, bots are kept off its computer.
    private var surfaces: [String: (computer: UUID, streamer: SurfaceStreamer, end: AnyCancellable)] = [:]
    private let transferRoot: URL
    private var idle = ComputerIdleWatch()
    /// Computers seen before they finished installing, as Windows does on its first start.
    private var installing: Set<UUID> = []
    /// What every bot a computer is assigned to is told once, as that it finished installing, with the apps told so far.
    private var installNotices: [(notice: ComputerIdleNotice, told: Set<String>, at: Date)] = []
    private var sweeper: Task<Void, Never>?
    var now: () -> Date = Date.init

    /// `listens` false answers only what `handle` is given, as in tests, which cannot sign a socket.
    /// Only Noodle Computer's own builds serve its socket: its channel trusts Noodle's apps, so another
    /// product's app that hosts the engine passes a `socket` of its own, or answers only `handle`.
    public init(store: ComputerStore, socket: URL? = nil, listens: Bool = true) throws {
        self.store = store
        if socket == nil, ComputerBuildIdentity.provider(Bundle.main.bundleIdentifier) == nil {
            throw ComputerBridgeError("Only \(ComputerBuildIdentity.production.appName) serves computers to Noodle. Give the provider a socket of this app's own.")
        }
        let endpoint = try socket ?? ComputerConnection.socketURL()
        transferRoot = endpoint.deletingLastPathComponent()
        watchInstallations()
        guard listens else { return }
        sweeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5 * 60))
                guard let self else { return }
                await self.sweepTerminals()
            }
        }
        let clients = socket == nil ? ComputerConnection.clientIDs : ComputerConnection.clientIDs + [ComputerBuildIdentity.testing.noodleIDs[0]]
        server = try ComputerConnectionServer(socket: endpoint, team: ComputerConnection.signingTeam(), clientIDs: clients, handler: {
            [weak self] request, peer in
            guard let self else { return .init(error: "Computer is closing.") }
            return await self.respond(request, peer: peer)
        }, surface: { [weak self] request, peer, socket in
            guard let self else { return .init(error: "Computer is closing.") }
            return await self.respond(request, peer: peer, surface: socket)
        })
    }
    private func respond(_ request: ComputerRequest, peer: String, surface: SurfaceSocket? = nil) async -> ComputerResponse {
        do { return try await handle(request, peer: peer, surface: surface) }
        catch { return .init(error: error.localizedDescription) }
    }
    /// Watches a computer an agent started, for the app the agent works through.
    func started(_ session: ComputerSession, peer: String, agentID: UUID?) {
        idle.started(session.id, caller: ComputerBuildIdentity.principal(for: peer), agentID: agentID, at: now())
    }
    /// What the app at `peer` is told once: computers its agents started and then left unused and, for Noodle's
    /// apps, which assign computers to bots, computers that finished installing or could not.
    public func idleNotices(for peer: String) -> [ComputerIdleNotice] {
        let caller = ComputerBuildIdentity.principal(for: peer)
        watchInstallations()
        var due: [ComputerIdleNotice] = []
        if !ComputerExternalPeer.isPeer(peer) {
            for index in installNotices.indices where !installNotices[index].told.contains(caller) {
                installNotices[index].told.insert(caller)
                due.append(installNotices[index].notice)
            }
        }
        return due + idle.due(for: caller, at: now()) { id in
            guard let session = store?.sessions.first(where: { $0.id == id }), session.phase == .running else { return nil }
            return .init(name: session.computer.name, watched: isWatched(id))
        }
    }
    /// Notes computers that are not installed yet, and those that since finished installing, once their services
    /// are there, or could not, for their bots, as ncomputerd tells them of its Windows. Asked whenever an app lists
    /// or asks what it is told, which Noodle and the Hub do every few seconds while they run.
    private func watchInstallations() {
        guard let store else { return }
        installNotices.removeAll { $0.at < now().addingTimeInterval(-24 * 60 * 60) }
        for session in store.sessions where Self.served(session.computer.kind) {
            let id = session.id, computer = session.computer
            if case .failed(let reason) = session.phase {
                guard installing.remove(id) != nil else { continue }
                tellAssigned(id, "\(computer.name) could not finish installing \(computer.kind.title): \(reason)")
            } else if !computer.installationComplete {
                installing.insert(id)
            } else if installing.contains(id), session.phase == .running, session.runtime?.servicesReady == true {
                installing.remove(id)
                tellAssigned(id, "\(computer.name) finished installing \(computer.kind.title) and is running. You can use it now.")
            }
        }
    }
    private func tellAssigned(_ computer: UUID, _ note: String) {
        installNotices.append((notice: ComputerIdleNotice(computerID: computer, agentID: nil, note: note, assigned: true), told: [], at: now()))
    }
    /// `stagingRoot` is where file transfers wait, when not beside the companion socket.
    public func handle(_ request: ComputerRequest, peer: String, surface socket: SurfaceSocket? = nil, stagingRoot: URL? = nil) async throws -> ComputerResponse {
        guard let store else { throw ComputerBridgeError("Computer is closing.") }
        let owner = ComputerBuildIdentity.principal(for: peer) + ":" + (request.agentID?.uuidString ?? "human")
        if request.operation == .terminalResolve {
            pruneTerminals()
            guard let terminal = terminals.terminal(request.terminalID), terminal.owner == owner else {
                throw ComputerBridgeError("Terminal session is unavailable or belongs to another agent.")
            }
            var response = ComputerResponse()
            response.computerID = terminal.computerID
            return response
        }
        if request.operation == .list {
            if request.capabilitiesOnly == true {
                var response = ComputerResponse()
                response.capabilities = ComputerCapabilities()
                return response
            }
            watchInstallations()
            var response = ComputerResponse(computers: store.sessions.filter { Self.served($0.computer.kind) }.map(Self.remote))
            response.capabilities = ComputerCapabilities()
            return response
        }
        if request.operation == .idle {
            var response = ComputerResponse()
            response.idle = idleNotices(for: peer)
            return response
        }
        if request.operation == .templates {
            var response = ComputerResponse()
            response.templates = ContainerRegistry.bundled.templates.map {
                ComputerTemplateSummary(id: $0.id, name: $0.name, description: $0.description, symbol: $0.symbol)
            }
            return response
        }
        if request.operation == .create, let draft = request.computer {
            // Only containers: a client never makes a computer out of this Mac itself.
            guard let template = ContainerRegistry.bundled.templates.first(where: { $0.id == draft.template }) else {
                throw ComputerBridgeError("\(ComputerAppIdentity.name) does not offer that kind of computer.")
            }
            guard store.creationStatus == nil else {
                throw ComputerBridgeError("\(ComputerAppIdentity.name) is making another computer. Try again when it finishes.")
            }
            var computer = template.makeComputer(name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines))
            computer.description = draft.description
            var appearance = ComputerAppearance()
            appearance.iconSymbol = draft.symbol
            appearance.iconColour = draft.colour ?? 0
            computer.appearance = appearance
            try computer.validate()
            guard await store.create(computer, source: nil, selects: false), let session = store.sessions.first(where: { $0.id == computer.id }) else {
                let message = store.creationWasCancelled ? "Making the computer was cancelled." : store.error ?? "The computer could not be made."
                store.error = nil
                throw ComputerBridgeError(message)
            }
            store.note(session, usedBy: peer)
            return ComputerResponse(computers: [Self.remote(session)])
        }
        guard let session = store.sessions.first(where: { $0.id == request.computerID }),
              let service = session.computer.kind.behavior.clientService else {
            throw ComputerBridgeError("This computer no longer exists or is not supported by this provider version.")
        }
        store.note(session, usedBy: peer)
        // Bots name themselves; apps outside Noodle are agents too. A person's start is not watched.
        let agentStarts = request.operation == .start && session.phase.canStart
            && (request.agentID != nil || ComputerExternalPeer.isPeer(peer))
        defer { if agentStarts, session.phase == .running { started(session, peer: peer, agentID: request.agentID) } }
        if ![.start, .stop, .setOwner, .update, .revoke].contains(request.operation) { idle.used(session.id, at: now()) }
        if request.operation == .setOwner {
            try store.setHubOwner(session, request.owner.map { HubOwner(id: $0.id, name: $0.name) }, from: peer)
            return .init()
        }
        if request.operation == .update, let draft = request.computer {
            // Only the name, description and icon here; a draft's resources (cpus, memoryGiB, diskGiB, networkEnabled)
            // are answered only by ncomputerd, for its administrator, until clients may change them here too (#404).
            var appearance = session.computer.appearance ?? ComputerAppearance()
            if let symbol = draft.symbol { appearance.iconSymbol = symbol }
            if let colour = draft.colour { appearance.iconColour = colour }
            // An error already showing in the window is not this edit's.
            let shown = store.error
            store.error = nil
            store.rename(session, name: draft.name, description: draft.description, appearance: appearance)
            let failure = store.error
            store.error = shown
            if let failure { throw ComputerBridgeError(failure) }
            return ComputerResponse(computers: [Self.remote(session)])
        }
        // Anything else, such as an update without its changes or an image update, is not answered as if the
        // computer were stopped or the caller's terminal gone.
        guard Self.handledPerComputer.contains(request.operation) else { throw ComputerBridgeError("Unsupported computer operation.") }
        if request.operation == .delete {
            // Only kinds clients make: this Mac itself is set up and removed in Noodle Computer.
            guard service.deletion else {
                throw ComputerBridgeError("Remove this computer in \(ComputerAppIdentity.name).")
            }
            if session.phase != .stopped { await store.stop(session) }
            guard session.canDelete else { throw ComputerBridgeError("Stop this computer before deleting it.") }
            let shown = store.error
            store.error = nil
            store.remove(session)
            let failure = store.error
            store.error = shown
            if let failure { throw ComputerBridgeError(failure) }
            return .init()
        }
        if request.operation == .stop {
            // A person using the computer live keeps it running until they close the view.
            if isWatched(session.id) { throw ComputerBridgeError("A person is using this computer right now. Try again when they're done.") }
            if session.phase != .stopped { await store.stop(session) }
            if case .failed(let message) = session.phase { throw ComputerBridgeError(message) }
            if session.phase == .stopped { idle.stopped(session.id) }
            return ComputerResponse(computers: [Self.remote(session)])
        }
        pruneTerminals()
        if request.operation == .revoke {
            await terminals.revoke(owner: owner, on: session.id)
            return .init()
        }
        // A person opening a stopped computer wakes it, as a bot starting it does.
        if request.operation == .start || request.operation == .terminalStream || (request.operation == .surfaceStream && service.liveView) {
            if session.phase.canStart { await store.start(session) }
        }
        if request.operation == .start {
            guard session.phase == .running else { throw ComputerBridgeError(session.phase.startFailureDescription) }
            return .init()
        }
        guard session.phase == .running, let runtime = session.runtime else {
            throw ComputerBridgeError(service.stoppedMessage(session.id))
        }
        guard runtime.servicesReady else {
            throw ComputerBridgeError("\(session.computer.kind.title) is still starting. Try again in a minute.")
        }
        if request.operation == .surfaceStream {
            guard service.liveView else { throw ComputerBridgeError("Unsupported computer operation.") }
            guard let socket else { throw ComputerBridgeError("A live view needs a connection of its own.") }
            try await surface(request, session: session, runtime: runtime, owner: owner, socket: socket)
            return .init()
        }
        // A person's own shell from Noodle Hub, as ncomputerd opens one.
        if request.operation == .terminalStream {
            guard let socket else { throw ComputerBridgeError("A terminal needs a connection of its own.") }
            let shell = try await runtime.openShell()
            if let columns = request.columns, let rows = request.rows { try? await shell.resize(columns: columns, rows: rows) }
            Task { await TerminalStream.relay(shell, over: socket) }
            return .init()
        }
        // A person using the computer live has it to themselves until they close the view: bots wait, while the person
        // may still move and browse their files.
        if request.agentID != nil, service.agentsWaitWhileWatched, isWatched(session.id),
           [.terminalOpen, .terminalWrite, .terminalResize, .fileUpload, .fileDownload].contains(request.operation) {
            throw ComputerBridgeError("A person is using this computer right now. Try again when they're done.")
        }
        // A path in the computer's home, `~` or `~/…`, is resolved by each kind's `transfer`, as ncomputerd's runs do
        // with their `home()`.
        if request.operation.isFileTransfer {
            guard let id = request.transferID, let path = request.path else {
                throw ComputerBridgeError("Missing broker file-transfer reference.")
            }
            let staging = try ComputerTransferFiles.staging(root: stagingRoot ?? transferRoot, id: id, create: false)
            let moved = try await runtime.transfer(request.operation == .fileUpload ? .upload : .download, path: path, staging: staging)
            var response = ComputerResponse()
            response.path = moved.path
            response.byteCount = moved.bytes
            return response
        }
        // A person browsing the computer's files, through the service its window's Files uses, with paths as transfers
        // take them. ncomputerd answers the same through its runs.
        if request.operation == .fileList || request.operation == .fileChange {
            guard let files = runtime.makeFilesModel(computerID: session.id)?.service, let requested = request.path else {
                throw ComputerBridgeError("This computer has no files to browse.")
            }
            let home: () async throws -> String = { try await files.homeDirectory() }
            let path = try GuestFile.normalize(try await GuestFile.resolve(requested, home: home))
            var response = ComputerResponse()
            if request.operation == .fileList {
                response.files = RemoteFile.ordered(try await files.list(path).map {
                    RemoteFile(name: $0.name, kind: $0.kind, size: $0.size, modified: $0.modified, version: $0.version)
                })
                response.path = path
                return response
            }
            var destination: String?
            if let requested = request.destination { destination = try GuestFile.normalize(try await GuestFile.resolve(requested, home: home)) }
            let change = request.change ?? ""
            let extra: [String] = change == "copy" ? [request.fileVersion ?? "", destination ?? ""] : change == "rename" ? [destination ?? ""] : []
            try await files.change(change, path: path, extra: extra)
            return response
        }
        // ncomputerd's macOS computers open terminals and move files through Noodle's agent in them, as Windows does;
        // the Mac's own macOS computers have no agent yet, so its kind answers for them without one until they do.
        if request.operation == .terminalOpen {
            return .init(terminalID: try await openTerminal(on: session, runtime: runtime, owner: owner, person: false), offset: 0, exited: false)
        }
        // Owned by the caller, on this computer as it runs now.
        func owned(_ id: UUID?) throws -> (UUID, ClientTerminals.Terminal) {
            try terminals.owned(id, by: owner, on: session.id, run: runtime)
        }
        if request.operation == .terminalList {
            var response = ComputerResponse()
            response.terminals = await terminals.list(of: owner, on: session.id)
            return response
        }
        if request.operation == .preview {
            // Even a legacy web request with a terminal must not accept another owner's ID.
            if let id = request.terminalID { _ = try owned(id) }
            let view = runtime.hasScreen(in: session) ? request.view ?? (request.terminalID != nil ? "terminal" : "web") : "terminal"
            var response = ComputerResponse()
            if view == "terminal" {
                let id = try ComputerPresentation.terminal(explicit: request.terminalID,
                    active: Array(terminals.open(of: owner, on: session.id).keys))
                let (_, terminal) = try owned(id)
                terminal.touched = now()
                response = try await terminal.shell.recent(8000)
                response.terminalID = id; response.exited = terminal.shell.exited
            } else {
                response.previewImage = try await runtime.previewImage(in: session, store: store)
            }
            response.computerID = session.id; response.view = view
            return response
        }
        let (id, terminal) = try owned(request.terminalID)
        terminal.touched = now()
        switch request.operation {
        case .terminalRead:
            var response = try await terminal.shell.read(from: request.offset ?? 0)
            response.terminalID = id; response.exited = terminal.shell.exited
            return response
        case .terminalWrite:
            guard !terminal.shell.exited else { throw ComputerBridgeError("This shell has exited. Open a new terminal session.") }
            try await terminal.shell.write(request.data ?? Data())
        case .terminalResize:
            try await terminal.shell.resize(columns: request.columns ?? 120, rows: request.rows ?? 30)
        case .terminalClose:
            await terminals.close(id)
        default: throw ComputerBridgeError("Unsupported computer operation.")
        }
        return .init()
    }

    /// What `handle` does with one computer, past its edits.
    static let handledPerComputer: Set<ComputerOperation> = [.delete, .stop, .revoke, .start, .surfaceStream, .fileUpload, .fileDownload,
                                                             .terminalOpen, .terminalList, .preview, .terminalRead, .terminalWrite, .terminalStream,
                                                             .terminalResize, .terminalClose, .fileList, .fileChange]

    /// Opens a client's shell. `person` for the person's own terminal, which is never closed for being idle.
    private func openTerminal(on session: ComputerSession, runtime: any ComputerRuntime, owner: String, person: Bool) async throws -> UUID {
        await sweepTerminals()
        try terminals.checkRoom(on: session.id)
        let shell = try await runtime.openShell()
        guard session.runtime === runtime, session.phase == .running else {
            await shell.close()
            throw ComputerBridgeError("The computer stopped while opening its terminal.")
        }
        return terminals.add(shell, computer: session.id, owner: owner, person: person, run: runtime, at: now())
    }

    /// Forgets shells on a computer that stopped or started again, whose runtime they went with.
    private func pruneTerminals() {
        guard let store else { return }
        terminals.prune { terminal in
            store.sessions.contains { $0.id == terminal.computerID && $0.runtime === terminal.run && $0.phase == .running }
        }
    }

    /// Closes agents' shells left idle at their prompt, as `AgentTerminalSweep` decides, and
    /// forgets shells that exited ten minutes ago.
    func sweepTerminals() async {
        pruneTerminals()
        await terminals.sweep(at: now(), watched: { self.isWatched($0) })
    }

    /// A person watching a running computer: its screen if it has one, else the terminal the card shows.
    private func surface(_ request: ComputerRequest, session: ComputerSession, runtime: any ComputerRuntime, owner: String,
                         socket: SurfaceSocket) async throws {
        if let screen = runtime.liveScreen(in: session) {
            let stream = streamer(screen.key, session: session, runtime: runtime, capture: screen.capture, apply: screen.apply)
            stream.fitChanged = { [weak stream] pixels in if let stream { screen.shown(stream, pixels) } }
            stream.attach(socket)
            return
        }
        // The terminal the card showed, else another of the bot's, else a new one: a terminal does
        // not outlive a restart.
        let open = terminals.open(of: owner, on: session.id)
        let id: UUID
        if let shown = request.terminalID, open[shown] != nil { id = shown }
        else if let other = open.max(by: { $0.value.touched < $1.value.touched })?.key { id = other }
        else { id = try await openTerminal(on: session, runtime: runtime, owner: owner, person: request.agentID == nil) }
        guard let terminal = terminals.terminal(id) else { throw ComputerBridgeError("The terminal is closed.") }
        streamer("terminal:\(id)", session: session, runtime: runtime, capture: { [weak terminal] in
            guard let shell = terminal?.shell else { return nil }
            return TerminalSurface.picture((try? await shell.recent(16_000))?.data ?? Data())
        }, apply: { [weak terminal] input in
            guard let terminal, !terminal.shell.exited, let bytes = TerminalSurface.bytes(for: input) else { return }
            terminal.touched = Date()
            try await terminal.shell.write(bytes)
        }).attach(socket)
    }

    private func streamer(_ key: String, session: ComputerSession, runtime: any ComputerRuntime,
                          capture: @escaping @MainActor () async throws -> (image: CGImage, size: CGSize)?,
                          apply: @escaping @MainActor (SurfaceInput) async throws -> Void) -> SurfaceStreamer {
        if let existing = surfaces[key] { return existing.streamer }
        let streamer = SurfaceStreamer(fullSize: true, capture: capture, apply: apply)
        // A live view goes with the run it showed, at once and however that ended, as ncomputerd ends its own: one kept
        // would hold bots off, and show the stopped run's screen when the computer started again.
        let end = session.$phase.combineLatest(session.$runtime).sink { [weak self] phase, current in
            guard phase != .running || current !== runtime else { return }
            self?.surfaces[key] = nil
            streamer.stop()
        }
        surfaces[key] = (session.id, streamer, end)
        return streamer
    }

    /// Someone is watching the computer live.
    private func isWatched(_ computer: UUID) -> Bool {
        surfaces.values.contains { $0.computer == computer && $0.streamer.isWatched }
    }

    /// Whether computers of this kind are offered to clients.
    public static func served(_ kind: ComputerKind) -> Bool { kind.behavior.clientService != nil }

    private static func remote(_ session: ComputerSession) -> RemoteComputer {
        let appearance = session.computer.appearance
        let icon = appearance?.iconImage
        return RemoteComputer(id: session.id, name: session.computer.name, description: session.computer.description, kind: session.computer.displayType,
            state: session.phase.label, symbol: appearance?.iconSymbol ?? session.computer.displaySymbol,
            colour: appearance?.iconColour ?? 0, icon: (icon?.count ?? 0) <= 65_536 ? icon : nil,
            hasWebDisplay: session.computer.hasScreen && session.computer.kind.behavior.clientService?.liveView == true,
            owner: session.computer.hubOwner.map { ComputerOwner(id: $0.id, name: $0.name) })
    }
}
