// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import Foundation
import HubWire
import NoodleCore
import NoodleRuntime

/// A noodlet a bot shared with someone posted to them, and the card it did so with, which opens it.
struct HubSharedNoodlet {
    let bot: UUID
    let card: LinkSource
}

/// The noodlets of the Hub's people: which are whose, and those run on a person's own device. The Hub hands out their
/// files and answers their pages' calls on data and secrets, which stay with Noodle Applet on this Mac.
/// Each opening gets a grant only its user's devices can use, for as long as they keep using it.
/// Applet is asked as the bot that made the noodlet, so it too checks the noodlet is the bot's.
@MainActor final class HubNoodlets {
    private struct Grant {
        let user: UUID
        let noodlet: UUID
        /// The bot that made it, as Applet knows it; nil on a person's own Mac for one no bot did.
        let bot: String?
        /// Whether the user may still open it, as they could when they did.
        let mayOpen: @MainActor () -> Bool
        let archive: UUID
        let indexed: Bool
        let personal: Bool
        let replay: Bool
        /// The archive's size, as Applets from before it was packed in the background tell it.
        let byteCount: Int
        var used: Date
        var copy: FileHandle?
        var copyRevision: String?
    }

    /// How long a grant lasts unused.
    static let lifetime: TimeInterval = 12 * 3600
    private let applets: any HubNoodletRunning
    private let access: HubAccess
    #if os(macOS) || os(Linux)
    let shares: HubNoodletShares
    #endif
    /// What bots shared with a user posted in their conversations with them.
    private let shared: (HubUser) throws -> [UUID: HubSharedNoodlet]
    private let sharedBots: () -> Set<UUID>?
    private let now: () -> Date
    var changed: ((UUID, LinkEvent) -> Void)?
    private var grants: [UUID: Grant] = [:]
    /// Calls arriving in pieces, by their id, until the last piece.
    private var pending: [UUID: (grant: UUID, total: Int, data: Data, started: Date)] = [:]

    /// Only the Hub knows which person a random store belongs to. Devices never see this index.
    private struct Store: Codable, Equatable {
        let id: UUID
        let user: UUID
        let bot: UUID?
        let noodlet: UUID
        var expires: Date?
        var copy: Bool?
    }
    private let index: URL
    private var stores: [Store]?
    private var maintenance: Task<Void, Never>?
    private var following: Task<Void, Never>?
    private struct Viewer {
        let store: UUID
        let permitted: @MainActor () -> Bool
    }
    private var viewers: [UUID: Viewer] = [:]
    private var purging = Set<UUID>()

    init(applets: any HubNoodletRunning, access: HubAccess, directory: URL, shared: @escaping (HubUser) throws -> [UUID: HubSharedNoodlet],
         sharedBots: @escaping () -> Set<UUID>? = { nil }, now: @escaping () -> Date) {
        self.applets = applets
        self.access = access
        #if os(macOS) || os(Linux)
        shares = HubNoodletShares(directory: directory, access: access, now: now)
        #endif
        self.shared = shared
        self.sharedBots = sharedBots
        self.now = now
        index = directory.appendingPathComponent("NoodletStores.json")
        if FileManager.default.fileExists(atPath: index.path) {
            stores = try? JSONDecoder().decode([Store].self, from: Data(contentsOf: index))
        } else { stores = [] }
        maintenance = Task { [weak self] in
            while !Task.isCancelled {
                self?.accessChanged()
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
    }

    deinit {
        maintenance?.cancel()
        following?.cancel()
    }

    /// One outstanding call per Hub. The companion wakes it when a local page commits a save.
    private func follow(_ initial: UUID?) {
        guard let initial, following == nil else { return }
        following = Task { [weak self, applets] in
            var token = initial
            defer { self?.following = nil }
            while !Task.isCancelled {
                guard let snapshot = self?.watching() else { return }
                var request = AppletRequest(.idle)
                request.changesAfter = token
                do {
                    let reply = try await applets.companion(request)
                    guard !Task.isCancelled, let cursor = reply.changeCursor else { return }
                    token = cursor
                    if let current = reply.activeViewers {
                        for id in snapshot.subtracting(current) { self?.viewers[id] = nil }
                    }
                    self?.receive(reply.changes)
                } catch {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                }
            }
        }
    }

    private func watching() -> Set<UUID>? {
        guard !viewers.isEmpty || grants.values.contains(where: { now().timeIntervalSince($0.used) < Self.lifetime }) else { return nil }
        return Set(viewers.keys)
    }

    func receive(_ changes: [AppletDataChange]?) {
        guard let changes else {
            var refreshed = Set<UUID>()
            for grant in grants.values where refreshed.insert(grant.noodlet).inserted {
                announce(grant.noodlet, bot: grant.bot, path: "", personalTo: nil)
            }
            return
        }
        for change in changes {
            guard let grant = grants.values.first(where: { $0.noodlet == change.noodlet }) else { continue }
            var person: UUID?
            if change.personal {
                if let slot = change.storeID {
                    person = stores?.first { $0.noodlet == change.noodlet && $0.id == slot && $0.expires == nil }?.user
                } else if access.isPersonal { person = access.users.first?.id }
                guard person != nil else { continue }
            }
            announce(change.noodlet, bot: grant.bot, path: change.path, personalTo: person)
        }
    }

    func closeViewers(all: Bool = false) {
        for (id, viewer) in viewers where all || !viewer.permitted() {
            viewers[id] = nil
            Task { [applets] in _ = try? await applets.companion(AppletRequest(.close, sessionID: id)) }
        }
    }

    private func save(_ next: [Store]) throws {
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(JSONEncoder().encode(next), to: index)
        stores = next
    }

    /// Retain data for 30 days from loss of the last way in, even when nobody has a page open.
    /// Expired IDs are never issued again, including while Applet is unavailable for cleanup.
    private var scheduledCheck: Task<Void, Never>?

    func botsChanged() {
        guard scheduledCheck == nil else { return }
        scheduledCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.scheduledCheck = nil
            self?.accessChanged()
        }
    }

    func accessChanged() {
        closeViewers()
        grants = grants.filter { _, grant in
            guard let user = access.users.first(where: { $0.id == grant.user }), !user.isSuspended,
                  access.offers(.noodlets, to: user) else { return false }
            return grant.mayOpen()
        }
        pending = pending.filter { grants[$0.value.grant] != nil }
        guard var next = stores, !next.isEmpty else { return }
        var cards = [UUID: [UUID: HubSharedNoodlet]]()
        let date = now()
        for i in next.indices {
            let entry = next[i]
            if let expires = entry.expires, expires <= date {
                purge(entry)
                continue
            }
            let allowed = access.users.first { $0.id == entry.user }.map { user in
                #if os(macOS) || os(Linux)
                if entry.copy == true { return shares.visible(entry.noodlet, to: user.id) != nil }
                #endif
                if keeps(noodletOf: entry.bot, for: user) { return true }
                if cards[user.id] == nil {
                    guard let listed = try? shared(user) else { return true }
                    cards[user.id] = listed
                }
                return entry.bot != nil && cards[user.id]?[entry.noodlet]?.bot == entry.bot
            } ?? false
            next[i].expires = allowed ? nil : (entry.expires ?? date.addingTimeInterval(30 * 86400))
        }
        if next != stores { try? save(next) }
    }

    private func purge(_ entry: Store) {
        guard purging.insert(entry.id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { purging.remove(entry.id) }
            #if os(macOS) || os(Linux)
            if entry.copy == true {
                do {
                    try shares.purge(entry.noodlet, slot: entry.id)
                    if let stores { try save(stores.filter { $0.id != entry.id }) }
                } catch { /* Retry on the next maintenance pass. */ }
                return
            }
            #endif
            var request = AppletRequest(.store)
            request.noodletID = entry.noodlet
            request.owner = entry.bot?.uuidString.lowercased()
            request.storeContext = .init(storeID: entry.id)
            request.store = .init(operation: "forgetPersonal")
            guard let response = try? await applets.companion(request), response.stored == .bool(true),
                  let stores else { return }
            try? save(stores.filter { $0.id != entry.id })
        }
    }

    private func storeID(for user: UUID, bot: UUID?, noodlet: UUID, copy: Bool? = nil) throws -> UUID {
        guard var next = stores else { throw LinkError("The Hub could not read its personal store index.") }
        if let i = next.firstIndex(where: {
            $0.user == user && $0.copy == copy && $0.noodlet == noodlet && $0.bot == bot && ($0.expires ?? .distantFuture) > now()
        }) {
            if next[i].expires != nil { next[i].expires = nil; try save(next) }
            return next[i].id
        }
        let id = UUID()
        next.append(Store(id: id, user: user, bot: bot, noodlet: noodlet, copy: copy))
        try save(next)
        return id
    }

    /// The user's own: those their bots made. On a person's own Mac also what no bot made, but nothing of a bot their
    /// devices do not see. Of a bot shared with them, only those it posted to them.
    private func items(of user: HubUser) async throws -> [AppletItem] {
        let listed = try await applets.currentNoodlets()
        if applets.streamOnly {
            guard access.isPersonal else { return [] }
            let selected = sharedBots()
            return listed.filter { item in
                guard let bot = item.bot.flatMap(UUID.init(uuidString:)) else { return false }
                return owns(bot, user) && selected?.contains(bot) != false
            }
        }
        let shared = try shared(user)
        return listed.filter { item in
            guard let bot = item.bot.flatMap(UUID.init(uuidString:)) else { return keeps(noodletOf: nil, for: user) && item.bot == nil }
            return owns(bot, user) || item.noodletID.flatMap { shared[$0] }?.bot == bot
        }
    }

    private func item(_ id: UUID, of user: HubUser) async throws -> AppletItem {
        guard let item = try await items(of: user).first(where: { $0.noodletID == id }) else {
            throw LinkError("That noodlet is not yours or no longer exists.")
        }
        return item
    }

    private func owns(_ bot: UUID, _ user: HubUser) -> Bool { access.owner(ofBot: bot) == user.id && !access.isHidden(bot) }

    func keeps(noodletOf bot: UUID?, for user: HubUser) -> Bool {
        if applets.streamOnly {
            guard access.isPersonal, let bot, sharedBots()?.contains(bot) != false else { return false }
        }
        return bot.map { owns($0, user) } ?? (access.isPersonal && access.users.first?.id == user.id)
    }

    func list(for user: HubUser) async throws -> [LinkKeptNoodlet] {
        let local: [LinkKeptNoodlet] = try await items(of: user).compactMap { item in
            guard let id = item.noodletID, let manifest = item.manifest else { return nil }
            let bot = item.bot.flatMap(UUID.init(uuidString:))
            // When its owner opened it is not theirs to know.
            return LinkKeptNoodlet(id: id, manifest: try JSONEncoder().encode(manifest), botID: bot,
                                   openedAt: applets.streamOnly || keeps(noodletOf: bot, for: user) ? item.openedAt : nil,
                                   pictureRevision: applets.streamOnly ? nil : item.pictureRevision,
                                   clipRevision: applets.streamOnly ? nil : item.clipRevision, hasControls: manifest.controls != nil,
                                   streamOnly: applets.streamOnly ? true : nil)
        }
        #if os(macOS) || os(Linux)
        return try local + shares.listing(for: user)
        #else
        return local
        #endif
    }

    /// A direct copy has one public UUID for everyone. Use the person's private slot
    /// as its pin key so other people's pins and ordering remain their own.
    func pinKey(_ id: UUID, for user: HubUser, creating: Bool = false) throws -> UUID {
        #if os(macOS) || os(Linux)
        if !access.isPersonal, shares.visible(id, to: user.id) != nil {
            if creating { return try storeID(for: user.id, bot: nil, noodlet: id, copy: true) }
            if let slot = stores?.first(where: {
                $0.copy == true && $0.user == user.id && $0.noodlet == id && ($0.expires ?? .distantFuture) > now()
            }) { return slot.id }
        }
        #endif
        return id
    }

    #if os(macOS) || os(Linux)
    func sharesChanged() {
        accessChanged()
        for person in access.users where !person.isSuspended { changed?(person.id, .noodletsChanged) }
    }

    func openCopy(_ id: UUID, for user: HubUser) throws -> LinkNoodlet? {
        guard let copy = shares.visible(id, to: user.id) else { return nil }
        let person = user.id
        let grant = UUID()
        grants = grants.filter { now().timeIntervalSince($0.value.used) < Self.lifetime }
        grants[grant] = Grant(user: person, noodlet: id, bot: nil, mayOpen: { [weak shares] in
            shares?.visible(id, to: person) != nil
        }, archive: grant, indexed: copy.indexDigest != nil, personal: true, replay: true, byteCount: copy.packed,
           used: now(), copy: try shares.open(copy), copyRevision: copy.revision)
        var opened = LinkNoodlet(grant: grant, noodletID: id, revision: copy.revision, byteCount: copy.bytes,
                                 manifest: copy.manifest, indexDigest: copy.indexDigest, archiveBytes: copy.packed)
        opened.shareOwnerID = copy.owner
        opened.personalStore = true
        opened.replaySafeWrites = true
        return opened
    }
    #endif

    /// Accepting somebody else's package permits storage, never execution in the Hub's network.
    /// Check the destination ID, not the source ID, which can still name a local bot's own package.
    private func requireHostPackage(_ id: UUID, for user: HubUser) throws {
        #if os(macOS) || os(Linux)
        if let copy = shares.copies.first(where: { $0.id == id }) {
            guard copy.permits(user.id) else { throw LinkError(LinkProtocol.noodletForgotten) }
            throw LinkError("Shared copies run on your device. This Hub can’t run or stream them.")
        }
        #endif
    }

    /// The bot that made one of the user's own noodlets; nil for one no bot did.
    func maker(of id: UUID, for user: HubUser) async throws -> UUID? {
        try requireHostPackage(id, for: user)
        return try await item(id, of: user).bot.flatMap(UUID.init(uuidString:))
    }

    func picture(of id: UUID, for user: HubUser) async throws -> Data? {
        #if os(macOS) || os(Linux)
        if let copy = shares.visible(id, to: user.id) { return shares.picture(of: copy) }
        #endif
        guard !applets.streamOnly else { return nil }
        _ = try await item(id, of: user)
        var request = AppletRequest(.info)
        request.noodletID = id
        request.includePreview = true
        let response = try await applets.companion(request)
        return response.mediaType == "image/png" ? response.data : nil
    }

    func clip(of id: UUID, from offset: Int, for user: HubUser) async throws -> (Data, Int) {
        guard !applets.streamOnly, let clip = try await item(id, of: user).clipID else { throw LinkError("That noodlet has no preview video.") }
        var request = AppletRequest(.artifact)
        request.artifactID = clip
        request.offset = offset
        let response = try await applets.companion(request)
        guard let data = response.data, let total = response.byteCount else { throw LinkError("Noodle Applet did not answer.") }
        return (data, total)
    }

    /// `operation` on a noodlet as Applet is asked for it, for `bot` or on a person's own Mac for them. Opened by the
    /// user whose bot made it, it is among those they opened last.
    private func request(_ operation: AppletOperation, _ noodlet: UUID, of bot: UUID?, by user: HubUser) -> AppletRequest {
        var request = AppletRequest(operation)
        request.noodletID = noodlet
        request.owner = bot?.uuidString.lowercased()
        if [.archive, .open].contains(operation), keeps(noodletOf: bot, for: user) { request.forPerson = true }
        return request
    }

    /// Starts a noodlet for the user to watch live, with the keys it plays with.
    func liveView(_ noodlet: UUID, of bot: UUID?, for user: HubUser, supportsViewer: Bool,
                  mayOpen: @escaping @MainActor () -> Bool) async throws -> (any HubLiveView, Gamepad?) {
        guard mayOpen() else { throw LinkError("This noodlet is no longer available.") }
        try requireHostPackage(noodlet, for: user)
        var start = request(.open, noodlet, of: bot, by: user)
        start.mode = "background"
        let ownsPage = keeps(noodletOf: bot, for: user)
        if applets.streamOnly && !ownsPage {
            throw LinkError("This applet is no longer shared.")
        }
        if access.isPersonal && ownsPage {
            start.owner = nil
        } else if supportsViewer {
            let owner = bot.flatMap(access.owner(ofBot:))
            let plan = access.users.first { $0.id == owner }?.plan
            let limit = access.plans.first { $0.id == plan }?.noodletByteLimit
            let bots = limit == nil ? [] : access.botOwners.compactMap { $0.value == owner ? $0.key : nil }
            start.viewer = try .init(storeID: storeID(for: user.id, bot: bot, noodlet: noodlet), limit: limit, bots: bots)
            start.resumeViewers = viewers.compactMap { id, viewer in
                viewer.store == start.viewer?.storeID && viewer.permitted() ? id : nil
            }
            start.streamed = !ownsPage
        } else {
            start.streamed = true
        }
        let started = try await applets.companion(start)
        guard let session = started.sessionID else { throw LinkError("Noodle Applet did not start the noodlet.") }
        let isolated = started.features?.contains(AppletResponse.viewerFeature) == true
        if start.viewer != nil && !isolated || !ownsPage && !isolated && started.features?.contains(AppletResponse.sharedStreamFeature) != true {
            throw LinkError("Update Applet on this Hub to open a shared stream.")
        }
        do {
            guard mayOpen() else { throw LinkError("This noodlet is no longer available.") }
            let view = try await applets.liveView(AppletRequest(.surfaceStream, sessionID: session))
            guard mayOpen() else { throw LinkError("This noodlet is no longer available.") }
            if let slot = start.viewer?.storeID {
                viewers[session] = Viewer(store: slot, permitted: mayOpen)
                follow(started.changeCursor)
            }
            return (view, started.controls)
        } catch {
            if isolated {
                viewers[session] = nil
                _ = try? await applets.companion(AppletRequest(.close, sessionID: session))
            }
            throw error
        }
    }

    /// Refuses a noodlet that needs what only the device in the person's hands has.
    func checkRunsHere(_ noodlet: UUID, of bot: UUID?, for user: HubUser) async throws -> Bool {
        try requireHostPackage(noodlet, for: user)
        let info = try await applets.companion(request(.info, noodlet, of: bot, by: user))
        guard info.permissions?.isEmpty != false else {
            throw LinkError("This noodlet uses the camera, microphone or screen, so it runs on your device. Update Noodle to open it.")
        }
        return info.features?.contains(AppletResponse.viewerFeature) == true
    }

    /// Answered at once with the size of its files, or when `packed`, for a device from before
    /// that, once its archive is written, with the archive's size.
    func open(_ noodlet: UUID, of bot: UUID?, for user: HubUser, packed: Bool = false,
              mayOpen: @escaping @MainActor () -> Bool) async throws -> LinkNoodlet {
        guard !applets.streamOnly else {
            throw LinkError("This applet runs live on the Mac. Update Noodle on this device to watch it.")
        }
        let request = request(.archive, noodlet, of: bot, by: user)
        let response = try await applets.companion(request)
        guard let archive = response.artifactID, let revision = response.revision, let byteCount = response.byteCount,
              let manifest = response.manifest else {
            throw LinkError("Update \(AppletBuildIdentity.current.appName) to open noodlets on your devices.")
        }
        var size = byteCount
        if packed {
            var read = AppletRequest(.artifact)
            read.artifactID = archive
            read.offset = 0
            read.owner = request.owner
            while true {
                let piece = try await applets.companion(read)
                if piece.data?.isEmpty == false || piece.done == true {
                    size = piece.byteCount ?? byteCount
                    break
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
        grants = grants.filter { now().timeIntervalSince($0.value.used) < Self.lifetime }
        let grant = UUID()
        guard mayOpen() else { throw LinkError(LinkProtocol.noodletForgotten) }
        let personal = response.features?.contains(AppletResponse.personalFeature) == true
        let replay = response.features?.contains(AppletResponse.replayFeature) == true
        grants[grant] = Grant(user: user.id, noodlet: noodlet, bot: request.owner, mayOpen: mayOpen,
                              archive: archive, indexed: response.indexDigest != nil, personal: personal, replay: replay, byteCount: byteCount, used: now())
        var opened = LinkNoodlet(grant: grant, noodletID: noodlet, revision: revision, byteCount: size,
                                 manifest: try JSONEncoder().encode(manifest), indexDigest: response.indexDigest,
                                 archiveBytes: response.archiveBytes, indexPending: response.indexPending)
        follow(response.changeCursor)
        opened.personalStore = personal ? true : nil
        opened.replaySafeWrites = replay ? true : nil
        return opened
    }

    /// A piece of the noodlet's archive from `offset`, and the archive's size; nothing and no size
    /// while Applet is still writing it.
    func archive(_ id: UUID, from offset: Int, for user: UUID) async throws -> (Data, Int) {
        let grant = try granted(id, to: user)
        if let file = grant.copy {
            guard offset >= 0, offset < grant.byteCount else { throw LinkError("Invalid archive offset.") }
            try file.seek(toOffset: UInt64(offset))
            return (try file.read(upToCount: LinkProtocol.chunkSize) ?? Data(), grant.byteCount)
        }
        var request = AppletRequest(.artifact)
        request.artifactID = grant.archive
        request.offset = offset
        request.owner = grant.bot
        let response = try await applets.companion(request)
        let data = response.data ?? Data()
        return (data, response.byteCount ?? (data.isEmpty ? 0 : grant.byteCount))
    }

    /// The grant names one opening, not a general content store. Recheck access after the companion answers.
    private func update(_ id: UUID, for user: UUID, offset: Int? = nil,
                        parts: [AppletPartRequest]? = nil) async throws -> AppletResponse {
        let grant = try granted(id, to: user)
        guard grant.indexed else { throw LinkError(LinkProtocol.unknownRequest) }
        var request = AppletRequest(.noodletUpdate)
        request.artifactID = grant.archive
        request.owner = grant.bot
        request.offset = offset
        request.partRequests = parts
        #if os(macOS) || os(Linux)
        if let revision = grant.copyRevision {
            guard let copy = shares.visible(grant.noodlet, to: user), copy.revision == revision else {
                throw LinkError(LinkProtocol.noodletForgotten)
            }
            let answer: Result<AppletResponse, Error>
            do { answer = .success(try await shares.update(request, of: copy)) }
            catch { answer = .failure(error) }
            _ = try granted(id, to: user)
            guard shares.visible(grant.noodlet, to: user)?.revision == revision else {
                throw LinkError(LinkProtocol.noodletForgotten)
            }
            return try answer.get()
        }
        #endif
        let result = try await applets.companion(request)
        _ = try granted(id, to: user)
        return result
    }

    func index(_ page: LinkNoodletIndexRequest, for user: UUID) async throws -> LinkResponse {
        guard page.offset >= 0 else { throw LinkError("Invalid index offset.") }
        let answer = try await update(page.grant, for: user, offset: page.offset)
        guard let data = answer.data, let total = answer.byteCount, !data.isEmpty,
              data.count <= LinkProtocol.chunkSize, page.offset < total, data.count <= total - page.offset else {
            throw LinkError("The noodlet index is unavailable.")
        }
        return .chunk(data: data, total: total)
    }

    func parts(_ batch: LinkNoodletPartsRequest, for user: UUID) async throws -> LinkResponse {
        guard (1...LinkNoodletPartsRequest.maximumParts).contains(batch.parts.count),
              batch.parts.allSatisfy({ $0.offset >= 0 && $0.offset < 1 << 20 && $0.id.utf8.count == 64 }) else {
            throw LinkError("Invalid noodlet part request.")
        }
        let answer = try await update(batch.grant, for: user, parts: batch.parts.map { .init(id: $0.id, offset: $0.offset) })
        guard let slices = answer.partSlices, !slices.isEmpty, slices.count <= batch.parts.count else {
            throw LinkError("The requested noodlet parts are unavailable.")
        }
        var budget = LinkProtocol.chunkSize
        return .noodletSlices(try zip(batch.parts, slices).map { asked, slice in
            guard slice.id == asked.id, slice.offset == asked.offset, !slice.data.isEmpty, slice.data.count <= budget else {
                throw LinkError("Invalid noodlet part reply.")
            }
            budget -= slice.data.count
            return .init(id: slice.id, offset: slice.offset, data: slice.data)
        })
    }

    /// Takes a piece of a page's call, and once it has them all, what the noodlet answered.
    func call(_ piece: LinkNoodletCall, for user: UUID) async throws -> Data? {
        let grant = try granted(piece.grant, to: user)
        pending = pending.filter { now().timeIntervalSince($0.value.started) < 300 }
        var sofar = pending.removeValue(forKey: piece.id) ?? (piece.grant, piece.total, Data(), now())
        guard sofar.grant == piece.grant, piece.offset == sofar.data.count, piece.total == sofar.total, piece.total <= AppletConnection.maxFrame, !piece.data.isEmpty,
              piece.offset + piece.data.count <= piece.total else { throw LinkError("The noodlet's call arrived out of order.") }
        sofar.data.append(piece.data)
        guard sofar.data.count == piece.total else {
            pending[piece.id] = sofar
            return nil
        }
        var request = AppletRequest(.store)
        request.noodletID = grant.noodlet
        request.owner = grant.bot
        var call = try JSONDecoder().decode(NoodletStoreCall.self, from: sofar.data)
        let bot = grant.bot.flatMap(UUID.init(uuidString:))
        let owner = bot.flatMap(access.owner(ofBot:)) ?? (access.isPersonal ? access.users.first?.id : nil)
        guard NoodletStoreCall.operations.contains(call.operation) else { throw LinkError("This operation is unavailable.") }
        guard !call.isPersonal || grant.personal else { throw LinkError("Update Applet for personal storage.") }
        if let age = call.writeAge, call.writeID == nil || !age.isFinite || age < 0 { throw LinkError("Invalid edit age.") }
        if call.writeID != nil, !call.isWrite || !grant.replay { throw LinkError("This edit cannot be replayed.") }
        #if os(macOS) || os(Linux)
        if grant.copy != nil {
            guard let copy = shares.visible(grant.noodlet, to: user) else { throw LinkError(LinkProtocol.noodletForgotten) }
            let slot = try storeID(for: user, bot: nil, noodlet: grant.noodlet, copy: true)
            let reply = try await shares.answer(call, copy: copy, user: user, slot: slot)
            _ = try granted(piece.grant, to: user)
            if call.isWrite, !reply.repeated, reply.value != .text("overtaken"), let path = call.path {
                announce(grant.noodlet, bot: nil, path: path, personalTo: call.isPersonal ? user : nil,
                         writer: user, pageID: call.pageID ?? piece.pageID)
            }
            return try JSONEncoder().encode(reply.value)
        }
        #endif
        if call.operation == "secret", owner != user { return try JSONEncoder().encode(call.withoutSecrets()) }
        let plan = access.users.first { $0.id == owner }?.plan
        let limit = call.isWrite ? access.plans.first { $0.id == plan }?.noodletByteLimit : nil
        if call.isPersonal || call.writeID != nil || limit != nil {
            guard grant.personal else { throw LinkError("Update Applet to store this edit.") }
            let bots = limit == nil ? [] : access.botOwners.compactMap { $0.value == owner ? $0.key : nil }
            request.storeContext = try AppletStoreContext(storeID: storeID(for: user, bot: bot, noodlet: grant.noodlet), limit: limit, bots: bots, localOwner: access.isPersonal && user == owner)
        }
        let writing = call.isWrite
        // Older companions must reject retryable writes rather than commit them without a receipt.
        if call.writeID != nil && call.operation == "write" { call.operation = "writeOnce" }
        request.store = call
        let reply = try await applets.companion(request)
        _ = try granted(piece.grant, to: user)
        if call.operation == "secret", let bot, access.owner(ofBot: bot) != user {
            return try JSONEncoder().encode(call.withoutSecrets())
        }
        if writing, reply.stored == .bool(true), reply.repeatedWrite != true, let path = call.path {
            announce(grant.noodlet, bot: grant.bot, path: path, personalTo: call.isPersonal ? user : nil,
                     writer: user, pageID: call.pageID ?? piece.pageID)
        }
        return try JSONEncoder().encode(reply.stored ?? .null)
    }

    private func announce(_ noodlet: UUID, bot: String?, path: String, personalTo: UUID?,
                          writer: UUID? = nil, pageID: UUID? = nil) {
        var sent = Set<UUID>()
        for target in grants.values where target.noodlet == noodlet && target.bot == bot {
            guard personalTo == nil || target.user == personalTo, !sent.contains(target.user),
                  now().timeIntervalSince(target.used) < Self.lifetime,
                  let person = access.users.first(where: { $0.id == target.user }), !person.isSuspended,
                  access.offers(.noodlets, to: person), target.mayOpen() else { continue }
            sent.insert(target.user)
            changed?(target.user, .noodletDataChanged(noodletID: noodlet, path: path, personal: personalTo != nil,
                                                          pageID: target.user == writer ? pageID : nil))
        }
    }

    private func granted(_ id: UUID, to user: UUID) throws -> Grant {
        guard var grant = grants[id], grant.user == user, now().timeIntervalSince(grant.used) < Self.lifetime,
              let person = access.users.first(where: { $0.id == user }), !person.isSuspended,
              access.offers(.noodlets, to: person), grant.mayOpen() else {
            if grants[id]?.user == user { grants[id] = nil; pending = pending.filter { $0.value.grant != id } }
            throw LinkError(LinkProtocol.noodletForgotten)
        }
        grant.used = now()
        grants[id] = grant
        return grant
    }
}
