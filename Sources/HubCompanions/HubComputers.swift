// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
import HubCore
import HubLink
import NoodleComputerTools
import NoodleCore
import Observation

/// The computers people keep through the Hub, in Noodle Computer on the Hub's Mac or ncomputerd on Linux.
/// Each belongs to the user it was made for and reaches a bot only when that user assigns it.
@MainActor public final class HubComputers {
    /// Called after grants change, so bots' skills follow.
    public var onAssignmentsChange: (() -> Void)?
    /// Called with what to tell a bot whose computers changed, so it knows to use them, or to stop.
    public var onNote: ((_ bot: UUID, _ note: String) -> Void)?
    /// Called with the person whose computers changed other than from their own devices, as when the admin lends
    /// them one or takes it back, so their devices list them again.
    public var onChanged: ((_ user: UUID) -> Void)?

    private let root: URL
    private let access: HubAccess
    private let assignments: ToolAssignmentStore
    private let call: ComputerToolProvider.Transport
    private let stagingRoot: @Sendable () throws -> URL
    /// Files people move between their devices and computers, kept here between pieces.
    private var transfers: [FileTransfer.Key: FileTransfer] = [:]
    private let surface: @Sendable (ComputerRequest) async throws -> SurfaceSocket
    private var registry: ComputerAssignments
    /// What bots were last handed, which leaves out the computers of people without computers.
    private var published: [UUID: Set<String>] = [:]
    /// When a computer was last asked for its screen, so cards that come and go don't ask each time.
    private var screenAsked: [UUID: Date] = [:]
    /// Computers being made for each user, which count towards their plan's limit already.
    private var making: [UUID: Int] = [:]

    #if os(macOS)
    /// `surface` opens a live view of a computer; by default in Noodle Computer on this Mac.
    public convenience init(root: URL, access: HubAccess, tools: ToolProviderRegistry, assignments: ToolAssignmentStore,
                            stagingRoot: @escaping @Sendable () throws -> URL = ComputerToolProvider.liveStagingRoot,
                            call: @escaping ComputerToolProvider.Transport,
                            surface: (@Sendable (ComputerRequest) async throws -> SurfaceSocket)? = nil) {
        self.init(root: root, access: access, tools: tools, assignments: assignments, stagingRoot: stagingRoot, call: call,
                  openSurface: surface ?? { try await ComputerConnection.openSurface($0, socket: ComputerConnection.socketURL(), team: ComputerConnection.signingTeam()) })
    }
    #endif

    /// `stagingRoot` is where files pass between bots and the computers, which the provider reads too;
    /// `openSurface` opens a live view of a computer.
    public init(root: URL, access: HubAccess, tools: ToolProviderRegistry, assignments: ToolAssignmentStore,
                stagingRoot: @escaping @Sendable () throws -> URL, call: @escaping ComputerToolProvider.Transport,
                openSurface: @escaping @Sendable (ComputerRequest) async throws -> SurfaceSocket) {
        self.root = root
        self.access = access
        self.assignments = assignments
        self.call = call
        self.stagingRoot = stagingRoot
        self.surface = openSurface
        registry = (try? ComputerAssignments.load(root: root)) ?? ComputerAssignments()
        try? tools.register(ComputerToolProvider(stagingRoot: stagingRoot, transport: call))
        publish()
        watchOffers()
    }

    public func computers(for user: HubUser) -> [RemoteComputer] {
        registry.computers.filter { access.owner(ofComputer: $0.id) == user.id }
    }

    /// The user's computers as their devices see them: none while the Hub or their plan leaves computers out.
    public func link(for user: HubUser) -> [LinkComputer] {
        guard access.offers(.computers, to: user) else { return [] }
        return computers(for: user).map { link($0, for: user) }
    }

    public func link(_ computer: RemoteComputer, for user: HubUser) -> LinkComputer {
        let bots = registry.agents.compactMap { key, ids -> UUID? in
            guard ids.contains(computer.id), let bot = UUID(uuidString: key), access.canAssignTools(to: bot, for: user) else { return nil }
            return bot
        }
        return LinkComputer(id: computer.id, name: computer.name, description: computer.description, kind: computer.kind,
                            state: computer.state, symbol: computer.symbol, colour: computer.colour, icon: computer.icon,
                            botIDs: bots.sorted { $0.uuidString < $1.uuidString }, hasDesktop: computer.hasWebDisplay, release: computer.release)
    }

    /// The kinds of computer Noodle Computer on this Mac can make.
    public func templates() async throws -> [ComputerTemplateSummary] {
        try await manage(ComputerRequest(.templates)).templates ?? []
    }

    /// The kinds of computer the user may make: those Noodle Computer can make that their plan includes.
    public func templates(for user: HubUser) async throws -> [ComputerTemplateSummary] {
        try access.checkOffers(.computers, to: user)
        let offered = try await templates()
        guard access.computerTypes(for: user) != nil else { return offered }
        let allowed = offered.filter { access.allowsComputerType($0.id, for: user) }
        if allowed.isEmpty, !offered.isEmpty { throw LinkError("Your plan does not include any kind of computer this Hub offers.") }
        return allowed
    }

    /// Makes a computer for the user. It reaches no bot until assigned.
    public func create(_ draft: ComputerDraft, for user: HubUser) async throws -> RemoteComputer {
        try access.checkOffers(.computers, to: user)
        // Whatever the device offered: one from before plans chose kinds offers every kind.
        guard access.allowsComputerType(draft.template, for: user) else { throw LinkError("Your plan does not include this kind of computer.") }
        if let limit = access.computerLimit(for: user), computers(for: user).count + making[user.id, default: 0] >= limit {
            throw HubAccess.limitReached(limit, "computer", "computers")
        }
        making[user.id, default: 0] += 1
        defer { making[user.id, default: 1] -= 1 }
        var request = ComputerRequest(.create)
        request.computer = draft
        guard let made = try await manage(request).computers?.first else { throw LinkError("Noodle Computer did not return the new computer.") }
        access.setOwner(user, ofComputer: made.id)
        do {
            try remember(made)
        } catch let saveError {
            // Keep ownership until the provider confirms removal, so refresh can recover a surviving computer.
            do { _ = try await call(ComputerRequest(.delete, computerID: made.id)).checked() }
            catch {
                throw LinkError("The Hub could not save the new computer or confirm its removal. "
                    + "Check Noodle Computer for \(made.id.uuidString) before retrying. \(error.localizedDescription)")
            }
            access.setOwner(nil, ofComputer: made.id)
            throw saveError
        }
        return made
    }

    public func update(_ id: UUID, with draft: ComputerDraft, for user: HubUser) async throws -> RemoteComputer {
        try owned(id, by: user)
        var request = ComputerRequest(.update, computerID: id)
        request.computer = draft
        guard let changed = try await manage(request).computers?.first else { throw LinkError("Noodle Computer did not return the computer.") }
        try remember(changed)
        return changed
    }

    /// Moves one of the user's computers to the Trash on the Hub's Mac; its bots lose it.
    public func delete(_ id: UUID, for user: HubUser) async throws {
        try owned(id, by: user)
        _ = try await manage(ComputerRequest(.delete, computerID: id))
        let before = registry
        var next = registry
        next.computers.removeAll { $0.id == id }
        for key in next.agents.keys { next.agents[key]?.remove(id) }
        try next.save(root: root)
        registry = next
        access.setOwner(nil, ofComputer: id)
        publish()
        tell(changedFrom: before)
    }

    /// What was last on a computer's screen. A running one is asked, at most every `screenAge`, and never started for it;
    /// the picture is kept for when it is off. Only its owner sees it: the file is named for them too, so whoever the
    /// computer goes to next finds none.
    public func screen(of id: UUID, for user: HubUser) async -> Data? {
        guard access.offers(.computers, to: user), let computer = computers(for: user).first(where: { $0.id == id }),
              computer.hasWebDisplay != false else { return nil }
        let file = screens.appendingPathComponent(screenName(id, of: user.id))
        if computer.state == "Running", screenAsked[id].map({ -$0.timeIntervalSinceNow > Self.screenAge }) ?? true {
            screenAsked[id] = Date()
            var request = ComputerRequest(.preview, computerID: id)
            request.view = "web"
            if let picture = try? await call(request).checked().previewImage, keeps(id, for: user) {
                try? FileManager.default.createDirectory(at: screens, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? picture.write(to: file, options: .atomic)
            }
        }
        return try? Data(contentsOf: file)
    }

    static let screenAge: TimeInterval = 20
    private var screens: URL { root.appendingPathComponent("ComputerScreens", isDirectory: true) }
    private func screenName(_ computer: UUID, of user: UUID) -> String { "\(user.uuidString)-\(computer.uuidString).jpg" }

    /// Deletes the pictures of computers that are gone or somebody else's now.
    private func forgetScreens() {
        let kept = Set(registry.computers.compactMap { computer in access.owner(ofComputer: computer.id).map { screenName(computer.id, of: $0) } })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: screens.path)) ?? [] where !kept.contains(name) {
            try? FileManager.default.removeItem(at: screens.appendingPathComponent(name))
        }
    }

    /// A live view of one of the user's computers, its display or the bot's terminal, or with no bot the user's own: video down
    /// the socket, what the person does up it. While it is open, bots cannot stop the computer.
    public func openSurface(computer: UUID, terminal: UUID?, bot: UUID?, for user: HubUser) async throws -> SurfaceSocket {
        try owned(computer, by: user)
        do { return try await surface(ComputerRequest(.surfaceStream, computerID: computer, agentID: bot, terminalID: terminal)) }
        catch {
            // A Noodle Computer from before live views cannot say why; the Hub names the app to update.
            var capabilities = ComputerRequest(.list)
            capabilities.capabilitiesOnly = true
            if let listed = try? await call(capabilities), !(listed.capabilities?.features ?? []).contains(SurfaceSocket.feature) {
                throw LinkError("Update \(ComputerBuildIdentity.current.appName) to watch it live.")
            }
            throw error
        }
    }

    // MARK: Files, as a person browses them from a device

    /// A folder in one of the user's computers, as Noodle Computer's Files lists it.
    public func files(_ folder: LinkComputerFiles, for user: HubUser) async throws -> LinkComputerFolder {
        try owned(folder.computerID, by: user)
        var request = ComputerRequest(.fileList, computerID: folder.computerID)
        request.path = folder.path
        let response = try await browse(request)
        return LinkComputerFolder(path: response.path ?? folder.path, files: (response.files ?? []).map {
            LinkComputerFile(name: $0.name, kind: $0.kind, size: $0.size, modified: Date(timeIntervalSince1970: TimeInterval($0.modified)), version: $0.version)
        })
    }

    public func change(_ change: LinkComputerFileChange, for user: HubUser) async throws {
        try owned(change.computerID, by: user)
        var request = ComputerRequest(.fileChange, computerID: change.computerID)
        request.path = change.path
        request.change = change.change
        request.destination = change.destination
        request.fileVersion = change.version
        _ = try await browse(request)
    }

    /// The first request stages the whole file on the Hub. Later requests read pieces of that snapshot.
    public func download(_ fetch: LinkComputerFileFetch, for user: HubUser) async throws -> LinkResponse {
        try owned(fetch.computerID, by: user)
        let key = FileTransfer.Key(user: user.id, computer: fetch.computerID, path: fetch.path, upload: false)
        if fetch.offset == 0 {
            let transfer = try begin(key, copyID: fetch.copyID)
            return try await copy(transfer, key: key)
        }
        guard let transfer = transfers[key], transfer.copyID == fetch.copyID, case .success? = transfer.result else {
            throw LinkError("Download the file again.")
        }
        return try chunk(transfer, key: key, offset: fetch.offset)
    }

    private func chunk(_ transfer: FileTransfer, key: FileTransfer.Key, offset: Int) throws -> LinkResponse {
        guard offset >= 0, Int64(offset) <= transfer.size else { throw LinkError("Download the file again.") }
        let data = try transfer.read(at: Int64(offset), count: LinkProtocol.chunkSize)
        if Int64(offset + data.count) >= transfer.size { transfers.removeValue(forKey: key)?.discard() }
        return .chunk(data: data, total: Int(transfer.size))
    }

    /// The last piece starts the copy into the computer.
    public func upload(_ piece: LinkComputerFilePiece, for user: HubUser) async throws -> LinkResponse {
        try owned(piece.computerID, by: user)
        guard piece.size >= 0, piece.size <= ComputerTransferFiles.limit else { throw LinkError("Files up to 8 GB move this way.") }
        let key = FileTransfer.Key(user: user.id, computer: piece.computerID, path: piece.path, upload: true)
        if piece.offset == 0 {
            try begin(key, copyID: piece.copyID).size = piece.size
        }
        guard let transfer = transfers[key], transfer.copyID == piece.copyID, transfer.copy == nil, transfer.result == nil else {
            throw LinkError("Upload the file again.")
        }
        guard transfer.size == piece.size, transfer.written == piece.offset, Int64(piece.data.count) <= piece.size - piece.offset else {
            transfers.removeValue(forKey: key)?.discard()
            throw LinkError("Upload the file again.")
        }
        do { try transfer.append(piece.data) } catch { transfers.removeValue(forKey: key)?.discard(); throw error }
        guard transfer.written == transfer.size else { return .done }
        return try await copy(transfer, key: key)
    }

    private func begin(_ key: FileTransfer.Key, copyID: UUID?) throws -> FileTransfer {
        sweepTransfers()
        guard transfers[key]?.copy == nil else { throw LinkError("Wait for the current copy to finish.") }
        if let copyID, transfers.contains(where: { $0.key.user == key.user && $0.value.copyID == copyID }) {
            throw LinkError("That transfer has already started.")
        }
        transfers.removeValue(forKey: key)?.discard()
        let transfer = try FileTransfer(root: stagingRoot(), copyID: copyID)
        transfers[key] = transfer
        return transfer
    }

    /// A new device asks again while the provider works. Older devices only understand the final answer.
    private func copy(_ transfer: FileTransfer, key: FileTransfer.Key) async throws -> LinkResponse {
        var request = ComputerRequest(key.upload ? .fileUpload : .fileDownload, computerID: key.computer)
        request.path = key.path
        request.transferID = transfer.id
        transfer.lastPoll = .now
        transfer.copy = Task {
            do {
                try Task.checkCancellation()
                let count = try await browse(request).byteCount
                if key.upload {
                    guard count == transfer.size else {
                        throw LinkError("The computer did not confirm the complete upload. Check the file before retrying.")
                    }
                } else {
                    guard let count, count >= 0, count <= ComputerTransferFiles.limit else {
                        throw LinkError("The computer did not say how large the file is.")
                    }
                    transfer.size = count
                }
                transfer.result = .success(())
            } catch { transfer.result = .failure(error) }
            transfer.copy = nil
            if key.upload { transfer.removePayload() }
        }
        if transfer.copyID != nil {
            // A lost device cannot leave a copy running indefinitely. Keep it through a short interruption.
            transfer.expiry = Task { [weak self, weak transfer] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: LinkClient.answerWait)
                    guard !Task.isCancelled, let self, let transfer, transfers[key] === transfer else { return }
                    if transfer.lastPoll.duration(to: .now) >= LinkClient.answerWait {
                        transfers.removeValue(forKey: key)?.discard()
                        return
                    }
                }
            }
            return .copyingComputerFile
        }
        await transfer.copy?.value
        guard transfers[key] === transfer else { throw LinkError("The file transfer has ended.") }
        return try answer(transfer, key: key)
    }

    public func computerFileCopy(id: UUID, cancel: Bool, for user: HubUser) throws -> LinkResponse {
        guard let (key, transfer) = transfers.first(where: { $0.key.user == user.id && $0.value.copyID == id }) else {
            throw LinkError("The file transfer has ended.")
        }
        if cancel {
            transfers.removeValue(forKey: key)?.discard()
            return .done
        }
        try owned(key.computer, by: user)
        transfer.lastPoll = .now
        transfer.touch()
        return try answer(transfer, key: key)
    }

    /// Keep the small upload receipt until expiry in case the answer to a poll is lost.
    private func answer(_ transfer: FileTransfer, key: FileTransfer.Key) throws -> LinkResponse {
        guard let result = transfer.result else { return .copyingComputerFile }
        do {
            try result.get()
            if key.upload {
                if transfer.copyID == nil { transfers.removeValue(forKey: key)?.discard() }
                return .done
            }
            return try chunk(transfer, key: key, offset: 0)
        } catch {
            transfers.removeValue(forKey: key)?.discard()
            throw error
        }
    }

    /// The user's own shell in one of their computers, on a connection of its own to the computer.
    public func terminal(_ open: LinkComputerTerminal, for user: HubUser) async throws -> any HubLiveView {
        try owned(open.computerID, by: user)
        var request = ComputerRequest(.terminalStream, computerID: open.computerID)
        request.columns = open.columns
        request.rows = open.rows
        do { return TerminalLiveView(socket: try await surface(request)) }
        catch {
            var capabilities = ComputerRequest(.list)
            capabilities.capabilitiesOnly = true
            if let listed = try? await call(capabilities), !(listed.capabilities?.features ?? []).contains(ComputerCapabilities.terminalStream) {
                throw LinkError("Update \(ComputerBuildIdentity.current.appName) to open its terminal.")
            }
            throw error
        }
    }

    /// Asks the computer, and says which app to update when it is too old to answer.
    private func browse(_ request: ComputerRequest) async throws -> ComputerResponse {
        do { return try await call(request).checked() }
        catch {
            try Task.checkCancellation()
            var capabilities = ComputerRequest(.list)
            capabilities.capabilitiesOnly = true
            if let listed = try? await call(capabilities), !(listed.capabilities?.features ?? []).contains(ComputerCapabilities.fileBrowser) {
                throw LinkError("Update \(ComputerBuildIdentity.current.appName) to browse its files.")
            }
            throw error
        }
    }

    /// Lets go of transfers left unfinished for an hour, as the staging folder does.
    private func sweepTransfers() {
        for (key, transfer) in transfers where transfer.touched.timeIntervalSinceNow < -3600 {
            transfers.removeValue(forKey: key)?.discard()
        }
    }

    /// Replaces which of the user's computers one of their bots may use.
    public func assign(_ ids: Set<UUID>, to bot: UUID, for user: HubUser) throws {
        guard access.canAssignTools(to: bot, for: user) else { throw LinkError("Choose one of your bots that runs here.") }
        try access.checkOffers(.computers, to: user)
        for id in ids { try owned(id, by: user) }
        let taken = registry.assigned(to: bot).subtracting(ids)
        let before = registry
        var next = registry
        next.agents[bot.uuidString] = ids.isEmpty ? nil : ids
        try next.save(root: root)
        registry = next
        publish()
        revoke(taken, from: bot)
        tell(changedFrom: before)
    }

    /// Tells each bot whose computers differ from `before` what it was given and what it no longer has.
    private func tell(changedFrom before: ComputerAssignments) {
        guard let onNote else { return }
        for key in Set(before.agents.keys).union(registry.agents.keys).sorted() {
            guard let bot = UUID(uuidString: key) else { continue }
            let had = before.assigned(to: bot), has = registry.assigned(to: bot)
            guard had != has else { continue }
            let note = ToolAssignmentNote.computers(had: had, has: has, listed: registry.computers + before.computers)
            if let note { onNote(bot, note) }
        }
    }

    public func assigned(to bot: UUID, for user: HubUser) -> Set<UUID> {
        access.canAssignTools(to: bot, for: user) && access.offers(.computers, to: user) ? registry.assigned(to: bot) : []
    }

    /// Ends a bot's terminals on a computer it just lost, as when the broker catches a revoked call.
    public func revoke(computer: UUID, agent: UUID) { revoke([computer], from: agent) }

    /// Computers the Hub's bots started and then left running unused, each told once.
    public func idle() async -> [ComputerIdleNotice] {
        (try? await call(ComputerRequest(.idle)).checked().idle) ?? []
    }

    /// Drops a deleted bot's grants and ends its terminals.
    public func forget(bot: UUID) {
        let taken = registry.assigned(to: bot)
        guard !taken.isEmpty else { return }
        var next = registry
        next.agents[bot.uuidString] = nil
        try? next.save(root: root)
        registry = next
        publish()
        revoke(taken, from: bot)
    }

    /// A removed user's computers stay in Noodle Computer; the Hub only stops lending them.
    public func removeComputers(of user: HubUser) {
        let ids = Set(computers(for: user).map(\.id))
        var next = registry
        next.computers.removeAll { ids.contains($0.id) }
        for key in next.agents.keys { next.agents[key]?.subtract(ids) }
        try? next.save(root: root)
        registry = next
        ids.forEach { access.setOwner(nil, ofComputer: $0) }
        publish()
        for id in ids {
            Task { [call] in
                var request = ComputerRequest(.setOwner, computerID: id)
                request.owner = nil
                _ = try? await call(request)
            }
        }
    }

    /// Reads the computers and grants again, after Noodle changed them in the same files on its owner's Mac.
    /// Throws rather than keep an older copy, which a later save would write over Noodle's.
    public func reloadAssignments() throws {
        registry = try ComputerAssignments.load(root: root)
    }

    /// Reads names and states from Noodle Computer; computers deleted there are dropped here.
    public func refresh() async {
        await reload()
        forgetScreens()
        await synchronizeOwners()
    }

    /// Tells Noodle Computer whom each of the Hub's computers is kept for, where it says otherwise,
    /// so it lists them under those people. A personal Mac's are its owner's own.
    public func synchronizeOwners() async {
        guard !access.isPersonal else { return }
        for computer in registry.computers {
            let owner = access.owner(ofComputer: computer.id).flatMap { id in access.users.first { $0.id == id } }
                .map { ComputerOwner(id: $0.id, name: $0.name) }
            guard computer.owner != owner else { continue }
            var request = ComputerRequest(.setOwner, computerID: computer.id)
            request.owner = owner
            // One from before owners says it cannot; it lists the computer under Hub alone.
            guard (try? await call(request).checked()) != nil,
                  let index = registry.computers.firstIndex(where: { $0.id == computer.id }) else { continue }
            var next = registry
            next.computers[index].owner = owner
            try? next.save(root: root)
            registry = next
        }
    }

    private func reload() async {
        guard let listed = try? await call(ComputerRequest(.list)).checked().computers else { return }
        let gone = Set(registry.computers.map(\.id)).subtracting(listed.map(\.id))
        var next = registry
        next.computers = listed.filter { access.owner(ofComputer: $0.id) != nil }
        for key in next.agents.keys { next.agents[key]?.subtract(gone) }
        guard next.computers != registry.computers || !gone.isEmpty else { return }
        try? next.save(root: root)
        registry = next
        gone.forEach { access.setOwner(nil, ofComputer: $0) }
        publish()
    }

    private func manage(_ request: ComputerRequest) async throws -> ComputerResponse {
        var handshake = ComputerRequest(.list)
        handshake.capabilitiesOnly = true
        try ComputerCapabilities.requireManagement(try await call(handshake).checked().capabilities)
        return try await call(request).checked()
    }

    // MARK: The administrator's

    /// Every computer Noodle Computer lends this Hub, with whom the Hub keeps each for, if anyone: those people made,
    /// and those added on Noodle Computer's side that nobody has yet, as an SSH computer added with ncomputerctl.
    public func everyComputer() async throws -> [(computer: RemoteComputer, owner: HubUser?)] {
        let listed = try await call(ComputerRequest(.list)).checked().computers ?? []
        return listed.map { computer in (computer, access.owner(ofComputer: computer.id).flatMap { id in access.users.first { $0.id == id } }) }
    }

    /// Hands a computer, by name or ID, to `user`, as one they made is theirs: listed for them, given to their bots as
    /// they choose. One already someone else's is not taken from them.
    public func lend(_ computer: String, to user: HubUser) async throws -> RemoteComputer {
        let (found, owner) = try await named(computer)
        if let owner {
            guard owner.id == user.id else {
                throw LinkError("\(found.name) is \(owner.name)'s. Take it back first, with noodlectl computer return.")
            }
            return found
        }
        access.setOwner(user, ofComputer: found.id)
        try remember(found)
        publish()
        onChanged?(user.id)
        await synchronizeOwners()
        return found
    }

    /// Takes a computer back from whoever has it, and from their bots; Noodle Computer keeps it, nobody's.
    public func takeBack(_ computer: String) async throws -> RemoteComputer {
        let (found, owner) = try await named(computer)
        let before = registry
        var next = registry
        next.computers.removeAll { $0.id == found.id }
        for key in next.agents.keys { next.agents[key]?.remove(found.id) }
        try next.save(root: root)
        registry = next
        access.setOwner(nil, ofComputer: found.id)
        publish()
        tell(changedFrom: before)
        if let owner { onChanged?(owner.id) }
        var request = ComputerRequest(.setOwner, computerID: found.id)
        request.owner = nil
        _ = try? await call(request).checked()
        return found
    }

    /// A computer by its ID, or its name whatever its case, apostrophes and quotes (James’s or James's).
    private func named(_ name: String) async throws -> (computer: RemoteComputer, owner: HubUser?) {
        // As Noodle Computer's own tools find one.
        let matches = NameMatching.matches(try await everyComputer(), named: name, id: \.computer.id, name: \.computer.name)
        guard matches.count < 2 else { throw LinkError("More than one computer is named \(name); name it by its ID, from noodlectl computer list.") }
        guard let found = matches.first else { throw LinkError("Noodle Computer has no computer named \(name).") }
        return found
    }

    private func remember(_ computer: RemoteComputer) throws {
        var next = registry
        if let index = next.computers.firstIndex(where: { $0.id == computer.id }) { next.computers[index] = computer }
        else { next.computers.append(computer) }
        try next.save(root: root)
        registry = next
    }

    private func owned(_ id: UUID, by user: HubUser) throws {
        try access.checkOffers(.computers, to: user)
        guard access.owner(ofComputer: id) == user.id, registry.computers.contains(where: { $0.id == id }) else {
            throw LinkError("That computer is not yours or no longer exists.")
        }
    }

    private func revoke(_ ids: Set<UUID>, from bot: UUID) {
        for id in ids {
            Task { [call] in _ = try? await call(ComputerRequest(.revoke, computerID: id, agentID: bot)) }
        }
    }

    /// Hands bots the computers they were given, except those of people the Hub or their plan leaves computers out for,
    /// whose computers wait for them to be back; ends the terminals of bots that just lost one so.
    private func publish() {
        forgetScreens()
        let granted = registry.toolAssignments(readable: true).filter { access.offers(.computers, toBot: $0.key) }
        let withheld = registry.toolAssignments(readable: true).filter { granted[$0.key] == nil }
        for (bot, ids) in withheld where published[bot] != nil { revoke(Set(ids.compactMap(UUID.init(uuidString:))), from: bot) }
        published = granted
        assignments.replace("computer", with: granted)
        onAssignmentsChange?()
    }

    /// Publishes again whenever who has computers may have changed: the Hub's or a plan's choice, someone's plan, or a
    /// bot's owner.
    private func watchOffers() {
        withObservationTracking { _ = (access.offersComputers, access.plans, access.users, access.botOwners) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.registry.toolAssignments(readable: true).filter({ self.access.offers(.computers, toBot: $0.key) }) != self.published {
                    self.publish()
                }
                self.watchOffers()
            }
        }
    }
}

/// A person's own shell, relayed whole and in order where a live view's video may skip.
private struct TerminalLiveView: HubLiveView {
    let socket: SurfaceSocket
    func relay(to stream: any LinkServerStream) { LinkSurface.relayTerminal(socket, to: stream) }
}

/// A file on its way between a person's device and one of their computers, staged where bots' transfers are.
@MainActor private final class FileTransfer {
    struct Key: Hashable {
        let user: UUID, computer: UUID, path: String, upload: Bool
    }
    let id = UUID()
    let payload: URL
    var size: Int64 = 0
    private(set) var written: Int64 = 0
    private(set) var touched = Date()

    let copyID: UUID?
    var copy: Task<Void, Never>?
    var expiry: Task<Void, Never>?
    var result: Result<Void, Error>?
    var lastPoll = ContinuousClock.now

    init(root: URL, copyID: UUID?) throws {
        self.copyID = copyID
        payload = try ComputerTransferFiles.staging(root: root, id: id, create: true)
    }

    func read(at offset: Int64, count: Int) throws -> Data {
        lastPoll = .now
        touch()
        let handle = try FileHandle(forReadingFrom: payload)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }

    func append(_ data: Data) throws {
        touch()
        if written == 0, !FileManager.default.createFile(atPath: payload.path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            throw LinkError("Cannot stage the upload.")
        }
        let handle = try FileHandle(forWritingTo: payload)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        written += Int64(data.count)
    }

    /// Keeps the staging folder's sweep, which goes by its folder's age, off a transfer still under way.
    func touch() {
        touched = Date()
        try? FileManager.default.setAttributes([.modificationDate: touched], ofItemAtPath: payload.deletingLastPathComponent().path)
    }

    func discard() {
        expiry?.cancel()
        copy?.cancel()
        removePayload()
    }

    func removePayload() { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
}

extension ComputerDraft {
    public init(_ draft: LinkComputerDraft) {
        self.init(template: draft.template, name: draft.name, description: draft.description, symbol: draft.symbol, colour: draft.colour)
    }
}

extension HubComputers: HubComputing {
    public func linkTemplates(for user: HubUser) async throws -> [LinkComputerTemplate] {
        try await templates(for: user).map { LinkComputerTemplate(id: $0.id, name: $0.name, description: $0.description, symbol: $0.symbol, kind: $0.kind, release: $0.release) }
    }

    public func create(_ draft: LinkComputerDraft, for user: HubUser) async throws -> LinkComputer {
        link(try await create(ComputerDraft(draft), for: user), for: user)
    }

    public func update(_ id: UUID, with draft: LinkComputerDraft, for user: HubUser) async throws -> LinkComputer {
        link(try await update(id, with: ComputerDraft(draft), for: user), for: user)
    }

    public func keeps(_ computer: UUID, for user: HubUser) -> Bool {
        computers(for: user).contains { $0.id == computer }
    }

    /// Each notice for the bot it names; one for a computer's bots for each bot it is assigned to.
    public func idleNotices() async -> [HubIdleNotice] {
        registry.addressed(await idle()).map { HubIdleNotice(agentID: $0.agentID, note: $0.note) }
    }

    public func liveView(computer: UUID, terminal: UUID?, bot: UUID?, for user: HubUser) async throws -> any HubLiveView {
        SurfaceLiveView(socket: try await openSurface(computer: computer, terminal: terminal, bot: bot, for: user))
    }
}
