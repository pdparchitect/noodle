import AppKit
import ComputerBridge
import ComputerCore
import Containerization
import Darwin
import Foundation
import LocalMacCore

/// Computers an agent started and then left running unused. Each is reported once per idle
/// stretch to the app whose agent started it, so the agent can be asked to stop it. Computers
/// a person starts are never reported.
struct ComputerIdleWatch {
    static let running: TimeInterval = 30 * 60, unused: TimeInterval = 15 * 60
    struct Running { var name: String; var watched: Bool }
    private struct Use { var caller: String; var agentID: UUID?; var started: Date; var used: Date; var reported = false }
    private var uses: [UUID: Use] = [:]

    mutating func started(_ computer: UUID, caller: String, agentID: UUID?, at date: Date) {
        uses[computer] = Use(caller: caller, agentID: agentID, started: date, used: date)
    }
    /// Use by anyone counts, and starts a new stretch.
    mutating func used(_ computer: UUID, at date: Date) {
        uses[computer]?.used = date
        uses[computer]?.reported = false
    }
    mutating func stopped(_ computer: UUID) { uses[computer] = nil }
    /// `running` is nil for a computer that is not running; seen so, it is forgotten.
    mutating func due(for caller: String, at now: Date, running: (UUID) -> Running?) -> [ComputerIdleNotice] {
        var due: [ComputerIdleNotice] = []
        for (computer, use) in uses.sorted(by: { $0.value.started < $1.value.started }) {
            guard let state = running(computer) else { uses[computer] = nil; continue }
            if state.watched { used(computer, at: now); continue }
            guard use.caller == caller, !use.reported, now.timeIntervalSince(use.started) >= Self.running,
                  now.timeIntervalSince(use.used) >= Self.unused else { continue }
            uses[computer]?.reported = true
            let minutes = { (since: Date) in Int(now.timeIntervalSince(since) / 60) }
            due.append(ComputerIdleNotice(computerID: computer, agentID: use.agentID, note: "\(state.name) has been running for \(minutes(use.started)) minutes and nothing has used it for \(minutes(use.used)). If you no longer need it, stop it; its files stay."))
        }
        return due
    }
}

/// Agents' shells nobody closes: their bot ended, or lost their IDs when its session restarted or
/// its sign-in expired. Left open they fill the computer's terminal limit. A shell idle at its
/// prompt that no call has used for half an hour is closed; one running a command is kept however
/// long it runs. Where a computer cannot tell whether a command runs, a shell is kept six hours.
/// The person's own terminals, and any on a computer someone is watching, are never closed.
enum AgentTerminalSweep {
    static let idle: TimeInterval = 30 * 60, uncertain: TimeInterval = 6 * 60 * 60

    /// Whether to ask the computer if a command runs in the shell.
    static func suspect(used: Date, person: Bool, watched: Bool, exited: Bool, at now: Date) -> Bool {
        !person && !watched && !exited && now.timeIntervalSince(used) >= idle
    }
    /// `running` is nil where the computer cannot tell.
    static func closes(used: Date, running: Bool?, at now: Date) -> Bool {
        switch running {
        case true?: false
        case false?: now.timeIntervalSince(used) >= idle
        case nil: now.timeIntervalSince(used) >= uncertain
        }
    }
}

/// How an app outside Noodle is named as a peer, so it counts as an agent like a bot.
public enum ComputerExternalPeer {
    public static func peer(_ caller: UUID) -> String { "external:" + caller.uuidString.lowercased() }
    public static func isPeer(_ peer: String) -> Bool { peer.hasPrefix("external:") }
}

@MainActor public final class ComputerProvider {
    private weak var store: ComputerStore?
    private var server: ComputerConnectionServer?
    /// Clients' shells on every computer, by ID.
    private var terminals: [UUID: ProviderTerminal] = [:]
    /// Where a person watching remotely types and clicks, one per desktop view.
    /// Live views of displays and terminals. While one is watched, bots are kept off its computer.
    private var surfaces: [String: (computer: UUID, streamer: SurfaceStreamer)] = [:]
    private let transferRoot: URL
    private var idle = ComputerIdleWatch()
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
    /// What the app at `peer` is told once: computers its agents started and then left unused.
    public func idleNotices(for peer: String) -> [ComputerIdleNotice] {
        idle.due(for: ComputerBuildIdentity.principal(for: peer), at: now()) { id in
            guard let session = store?.sessions.first(where: { $0.id == id }), session.phase == .running else { return nil }
            return .init(name: session.computer.name, watched: isWatched(id))
        }
    }
    /// `stagingRoot` is where file transfers wait, when not beside the companion socket.
    public func handle(_ request: ComputerRequest, peer: String, surface socket: SurfaceSocket? = nil, stagingRoot: URL? = nil) async throws -> ComputerResponse {
        guard let store else { throw ComputerBridgeError("Computer is closing.") }
        let owner = ComputerBuildIdentity.principal(for: peer) + ":" + (request.agentID?.uuidString ?? "human")
        if request.operation == .terminalResolve {
            pruneTerminals()
            guard let id = request.terminalID, let terminal = terminals[id], terminal.owner == owner else {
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
            for (id, terminal) in terminals where terminal.owner == owner && terminal.computerID == session.id {
                await terminals.removeValue(forKey: id)?.shell.close()
            }
            return .init()
        }
        // A person opening a stopped computer wakes it, as a bot starting it does.
        if request.operation == .start || (request.operation == .surfaceStream && service.liveView) {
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
        // A person using the computer live has it to themselves until they close the view.
        if service.agentsWaitWhileWatched, isWatched(session.id),
           [.terminalOpen, .terminalWrite, .terminalResize, .fileUpload, .fileDownload].contains(request.operation) {
            throw ComputerBridgeError("A person is using this computer right now. Try again when they're done.")
        }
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
        if request.operation == .terminalOpen {
            return .init(terminalID: try await openTerminal(on: session, runtime: runtime, owner: owner, person: false), offset: 0, exited: false)
        }
        // Owned by the caller, on this computer as it runs now.
        func owned(_ id: UUID?) throws -> (UUID, ProviderTerminal) {
            guard let id, let terminal = terminals[id], terminal.owner == owner, terminal.computerID == session.id,
                  terminal.runtime === runtime else {
                throw ComputerBridgeError("Terminal session is unavailable or belongs to another agent.")
            }
            return (id, terminal)
        }
        if request.operation == .terminalList {
            var listed: [RemoteTerminal] = []
            for (id, terminal) in terminals.filter({ $0.value.owner == owner && $0.value.computerID == session.id }).sorted(by: { $0.value.opened < $1.value.opened }) {
                var running: Bool?
                if !terminal.shell.exited { running = await terminal.shell.runsCommand() }
                listed.append(summary(id, opened: terminal.opened, used: terminal.touched, running: running, exited: terminal.shell.exited))
            }
            var response = ComputerResponse()
            response.terminals = listed
            return response
        }
        if request.operation == .preview {
            // Even a legacy web request with a terminal must not accept another owner's ID.
            if let id = request.terminalID { _ = try owned(id) }
            let view = runtime.hasScreen(in: session) ? request.view ?? (request.terminalID != nil ? "terminal" : "web") : "terminal"
            var response = ComputerResponse()
            if view == "terminal" {
                let id = try ComputerPresentation.terminal(explicit: request.terminalID,
                    active: terminals.filter { $0.value.owner == owner && $0.value.computerID == session.id && !$0.value.shell.exited }.map(\.key))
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
            await terminals.removeValue(forKey: id)?.shell.close()
        default: throw ComputerBridgeError("Unsupported computer operation.")
        }
        return .init()
    }

    /// Opens a client's shell. `person` for the person's own terminal, which is never closed for being idle.
    private func openTerminal(on session: ComputerSession, runtime: any ComputerRuntime, owner: String, person: Bool) async throws -> UUID {
        await sweepTerminals()
        guard terminals.count < 64, terminals.values.filter({ $0.computerID == session.id && !$0.shell.exited }).count < 16 else {
            throw ComputerBridgeError("Too many terminal sessions. Close an unused session first.")
        }
        let shell = try await runtime.openShell()
        guard session.runtime === runtime, session.phase == .running else {
            await shell.close()
            throw ComputerBridgeError("The computer stopped while opening its terminal.")
        }
        terminals[shell.id] = ProviderTerminal(computerID: session.id, owner: owner, person: person, runtime: runtime, shell: shell, opened: now())
        return shell.id
    }

    /// Forgets shells on a computer that stopped or started again, whose runtime they went with.
    private func pruneTerminals() {
        guard let store else { return }
        terminals = terminals.filter { _, terminal in
            store.sessions.contains { $0.id == terminal.computerID && $0.runtime === terminal.runtime && $0.phase == .running }
        }
    }

    /// Closes agents' shells left idle at their prompt, as `AgentTerminalSweep` decides, and
    /// forgets shells that exited ten minutes ago.
    func sweepTerminals() async {
        pruneTerminals()
        let forgotten = now().addingTimeInterval(-600)
        for (id, terminal) in terminals where terminal.shell.exited && terminal.touched <= forgotten {
            await terminals.removeValue(forKey: id)?.shell.close()
        }
        for (id, terminal) in terminals where AgentTerminalSweep.suspect(used: terminal.touched, person: terminal.person,
                                                                           watched: isWatched(terminal.computerID), exited: terminal.shell.exited, at: now()) {
            let running = await terminal.shell.runsCommand()
            guard terminals[id] === terminal, !terminal.shell.exited, !isWatched(terminal.computerID),
                  AgentTerminalSweep.closes(used: terminal.touched, running: running, at: now()) else { continue }
            await terminals.removeValue(forKey: id)?.shell.close()
        }
    }

    private func summary(_ id: UUID, opened: Date, used: Date, running: Bool?, exited: Bool) -> RemoteTerminal {
        RemoteTerminal(id: id, opened: opened, used: used, running: exited ? false : running, exited: exited)
    }

    /// A person watching a running computer: its screen if it has one, else the terminal the card shows.
    private func surface(_ request: ComputerRequest, session: ComputerSession, runtime: any ComputerRuntime, owner: String,
                         socket: SurfaceSocket) async throws {
        if let screen = runtime.liveScreen(in: session) {
            streamer(screen.key, computer: session.id, capture: screen.capture, apply: screen.apply).attach(socket)
            return
        }
        // The terminal the card showed, else another of the bot's, else a new one: a terminal does
        // not outlive a restart.
        let open = terminals.filter { $0.value.owner == owner && $0.value.computerID == session.id && !$0.value.shell.exited }
        let id: UUID
        if let shown = request.terminalID, open[shown] != nil { id = shown }
        else if let other = open.max(by: { $0.value.touched < $1.value.touched })?.key { id = other }
        else { id = try await openTerminal(on: session, runtime: runtime, owner: owner, person: request.agentID == nil) }
        guard let terminal = terminals[id] else { throw ComputerBridgeError("The terminal is closed.") }
        streamer("terminal:\(id)", computer: session.id, capture: { [weak terminal] in
            guard let shell = terminal?.shell else { return nil }
            return TerminalSurface.picture((try? await shell.recent(16_000))?.data ?? Data())
        }, apply: { [weak terminal] input in
            guard let terminal, !terminal.shell.exited, let bytes = TerminalSurface.bytes(for: input) else { return }
            terminal.touched = Date()
            try await terminal.shell.write(bytes)
        }).attach(socket)
    }

    private func streamer(_ key: String, computer: UUID,
                          capture: @escaping @MainActor () async throws -> (image: CGImage, size: CGSize)?,
                          apply: @escaping @MainActor (SurfaceInput) async throws -> Void) -> SurfaceStreamer {
        if let existing = surfaces[key] { return existing.streamer }
        let streamer = SurfaceStreamer(capture: capture, apply: apply)
        surfaces[key] = (computer, streamer)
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
            hasWebDisplay: session.display != nil || session.computer.kind.behavior.clientService?.desktop == true,
            owner: session.computer.hubOwner.map { ComputerOwner(id: $0.id, name: $0.name) })
    }
}

/// A client's shell, with whose it is and the computer it runs in.
@MainActor private final class ProviderTerminal {
    let computerID: UUID
    let owner: String
    /// The person's own terminal, never closed for being idle.
    let person: Bool
    /// The runtime the shell was opened in; it goes with it.
    let runtime: any ComputerRuntime
    let shell: any ComputerShell
    let opened: Date
    var touched: Date
    init(computerID: UUID, owner: String, person: Bool, runtime: any ComputerRuntime, shell: any ComputerShell, opened: Date) {
        self.computerID = computerID; self.owner = owner; self.person = person
        self.runtime = runtime; self.shell = shell; self.opened = opened; touched = opened
    }
}
