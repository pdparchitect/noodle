// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletRuntime

/// One page or a fresh opening after reconnect. A grant never goes to disk.
struct NoodletDataLink: Sendable {
    let id: UUID
    let connected: @MainActor @Sendable () throws -> Bool
    let session: @Sendable () async throws -> LinkNoodletSession

    func send(_ call: NoodletStoreCall, edited: Date? = nil,
              now: @Sendable () -> Date = { Date() }) async throws -> NoodletValue {
        guard try await connected() else { throw LinkError("Offline", isUnreachable: true) }
        let current = try await session()
        func attempt() async throws -> NoodletValue {
            let item = await current.noodlet
            guard try await connected(), item.noodletID == id,
                  !call.isPersonal || item.personalStore == true,
                  edited == nil || item.replaySafeWrites == true else { throw AppletError("Storage is unavailable.") }
            var request = call
            if let edited {
                let age = now().timeIntervalSince(edited)
                guard age.isFinite, age <= NoodletSaves.lifetime else { throw AppletError("This edit expired.") }
                request.writeAge = max(0, age)
            }
            let remote = RemoteNoodletStore(supportsPersonalStore: item.personalStore == true, send: {
                try await current.sendPiece(grant: item.grant, id: $0, offset: $1, total: $2, data: $3)
            })
            let result = try await remote.perform(request)
            _ = try await connected() // Reject a reply for a pairing or listing that has gone away.
            return result
        }
        do { return try await attempt() }
        catch {
            guard try await current.renew(after: error) else { throw error }
            return try await attempt()
        }
    }
}

private extension LinkNoodletSession {
    // Another page call may have renewed the session between pieces.
    func sendPiece(grant: UUID, id: UUID, offset: Int, total: Int, data: Data) async throws -> Data? {
        guard noodlet.grant == grant else { throw LinkError(LinkProtocol.noodletForgotten) }
        return try await call(id: id, offset: offset, total: total, data: data)
    }
}

struct PhoneNoodletStore: NoodletStore {
    /// New for every page, even if this window restarts the same game.
    let pageID = UUID()
    let supportsPersonalStore: Bool
    let link: NoodletDataLink
    let saves: NoodletSaves?

    /// Let the page know only after its next read can see the change. A nil
    /// path is also sent when reconnecting or after the stream drops events.
    func prepareChange(_ change: HubPairing.NoodletChange) async -> Bool {
        guard change.pageID != pageID, change.personal != true || supportsPersonalStore,
              (try? await link.connected()) == true else { return false }
        if let saves {
            if change.path == nil { await saves.resume(using: link) }
            let changed = await saves.refresh(path: change.path, personal: change.personal, writer: change.pageID, using: link)
            if change.path != nil && !changed { return false }
        }
        return (try? await link.connected()) == true
    }

    func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
        guard !call.isPersonal || supportsPersonalStore else { throw AppletError("Personal storage is unavailable.") }
        var call = call
        if call.isWrite { call.pageID = pageID }
        if let saves, call.operation != "secret" { return try await saves.perform(call, using: link) }
        return try await link.send(call)
    }
}

/// One writer per pairing, user and noodlet, shared by all its windows. A replacement
/// supersedes an earlier unsent save to the same file. Its UUID names immutable bytes
/// on disk and is the Hub's receipt key. Only the small index needs atomic replacement.
actor NoodletSaves {
    static let lifetime: TimeInterval = 30 * 24 * 3600

    /// During a runner restart HubLibrary keeps the last successful list. A
    /// legacy empty reply is ambiguous, so do not delete any downloads for it.
    static func authoritative(unavailable: Bool?, disabled: Bool? = nil, empty: Bool) -> Bool {
        disabled != true && (unavailable == false || (unavailable == nil && !empty))
    }

    struct Status: Equatable, Sendable {
        var problem: String?
        var waiting = false
        var expired = false
    }
    private struct File: Codable, Equatable {
        var entry: NoodletEntry
        var bytes: UUID?
        var edited: Date?
        var onlineOnly: Bool?
        // A different opening may deliver this edit, even after relaunch.
        var pageID: UUID?
    }
    private struct Index: Codable {
        var personal = false
        var safe = false
        // Missing on phones with an older download. A read miss can mean
        // "does not exist" only after an unfiltered list from this store.
        var listed: Set<String>?
        var prepared: Set<String>?
        var expired = false
        var files: [String: File] = [:]
    }
    private let folder: URL
    private var index: Index?
    private var revoked = false
    private var draining = false
    private var waitingForDrain: [CheckedContinuation<Void, Never>] = []
    private var problem: String?
    private var next: NoodletDataLink?
    private let changed: @Sendable (Status) -> Void
    private let now: @Sendable () -> Date

    init(folder: URL, now: @escaping @Sendable () -> Date = { Date() },
         changed: @escaping @Sendable (Status) -> Void = { _ in }) {
        self.folder = folder
        self.now = now
        self.changed = changed
    }

    private var url: URL { folder.appendingPathComponent("index.plist") }
    private func blob(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString) }

    private func load() throws -> Index {
        guard !revoked else { throw AppletError("Access to this noodlet ended.") }
        if let index { return index }
        let fm = FileManager.default
        var saved = Index()
        if fm.fileExists(atPath: url.path) {
            saved = try PropertyListDecoder().decode(Index.self, from: Data(contentsOf: url))
        }
        // A crash between writing bytes and publishing the index can leave an orphan.
        let live = Set(saved.files.values.compactMap(\.bytes))
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            if let id = UUID(uuidString: name), !live.contains(id) { try? fm.removeItem(at: blob(id)) }
        }
        index = saved
        notify(saved)
        return saved
    }

    private func notify(_ state: Index) {
        let pending = state.files.values.contains { $0.edited != nil }
        if !pending { problem = nil }
        changed(Status(problem: problem, waiting: pending, expired: state.expired))
    }

    private func commit(_ updated: Index, writing: (UUID, Data)? = nil) throws {
        var state = updated
        for scope in state.listed ?? [] where state.prepared?.contains(scope) != true {
            let missing = state.files.contains {
                $0.key.hasPrefix(scope) && $0.value.bytes == nil && $0.value.onlineOnly != true
            }
            if !missing { state.prepared = (state.prepared ?? []).union([scope]) }
        }
        guard !revoked else { throw AppletError("Access to this noodlet ended.") }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        if let (id, bytes) = writing { try bytes.write(to: blob(id), options: options) }
        do { try PropertyListEncoder().encode(state).write(to: url, options: options) }
        catch {
            if let (id, _) = writing { try? fm.removeItem(at: blob(id)) }
            throw error
        }
        for (key, old) in index?.files ?? [:] {
            if let id = old.bytes, state.files[key]?.bytes != id { try? fm.removeItem(at: blob(id)) }
        }
        index = state
        notify(state)
    }

    /// The listing can disappear temporarily. Hide everything and keep only
    /// unsent bytes, inaccessible until a new listing and grant arrive.
    func hide() throws {
        try expire()
        var state = try load()
        state.listed = nil
        state.prepared = nil
        state.files = state.files.filter { $0.value.edited != nil }
        if state.files.isEmpty && !state.expired { revoke(); return }
        try commit(state)
        revoked = true
        next = nil
        index = nil
    }

    func revoke() {
        revoked = true
        next = nil
        index = nil
        try? FileManager.default.removeItem(at: folder)
        changed(Status())
    }

    func expire() throws {
        var state = try load()
        let cutoff = now().addingTimeInterval(-Self.lifetime)
        let remaining = state.files.filter { ($0.value.edited ?? .distantFuture) >= cutoff }
        guard remaining.count != state.files.count else { return }
        for (key, _) in state.files where remaining[key] == nil {
            state.listed?.remove(String(key.prefix(1)))
        }
        state.files = remaining
        state.expired = true
        try commit(state)
    }

    func acknowledgeExpiry() throws {
        var state = try load()
        state.expired = false
        try commit(state)
    }

    func personalStore() throws -> Bool {
        try expire()
        return try load().personal
    }

    static let needsConnection = AppletError("Open it once with a connection to use it offline.")

    func readyOffline() throws -> Bool {
        try expire()
        let current = try load()
        let ready = (current.listed ?? []).intersection(current.prepared ?? [])
        return ready.contains("s") && (!current.personal || ready.contains("p"))
    }

    /// Before the first offline opening, including older package-only downloads,
    /// require a real inventory for each store. Read bytes in the background.
    func prepare(using link: NoodletDataLink) async throws {
        guard try !readyOffline() else { return }
        do {
            guard try await link.connected() else { throw Self.needsConnection }
            for own in try load().personal ? [false, true] : [false] {
                _ = try await listing(personal: own, using: link)
            }
        } catch { throw Self.needsConnection }
    }

    func granted(_ item: LinkNoodlet) throws {
        var state = try load()
        let personal = item.personalStore == true, safe = item.replaySafeWrites == true
        if state.personal != personal || state.safe != safe {
            state.personal = personal
            state.safe = safe
            try commit(state)
        }
    }

    private static let maxFiles = 1024
    private static let maxBytes = 64 * 1_048_576

    private func bytes(_ data: String?) throws -> Data {
        let limit = NoodletStoreCall.fileLimit
        guard let data, data.utf8.count <= (limit / 3 + 1) * 4, let bytes = Data(base64Encoded: data), bytes.count <= limit
        else { throw AppletError("Data must be base64 within 16 MiB.") }
        return bytes
    }

    /// Count only actual downloads. Even an oversized shared store keeps its
    /// directory so that uncached files are distinguished from new paths.
    private func fits(_ state: Index, key: String, size: Int) -> Bool {
        if state.files[key]?.onlineOnly == true { return false }
        var count = 1, total = size
        for (name, file) in state.files where name.first == key.first && name != key && file.onlineOnly != true {
            count += 1
            total += file.entry.size
        }
        return count <= Self.maxFiles && total <= Self.maxBytes
    }

    private func replace(_ key: String, path: String, data: String?, edit: Bool, pageID: UUID? = nil) throws {
        var state = try load()
        guard let data else {
            if state.files.removeValue(forKey: key) != nil { try commit(state) }
            return
        }
        let content = try bytes(data)
        let date = now(), id = UUID()
        let entry = NoodletEntry(path: path, size: content.count, modified: date.ISO8601Format())
        if !fits(state, key: key, size: content.count) {
            guard !edit else { throw AppletError("Offline storage holds up to 1,024 files and 64 MiB.") }
            state.files[key] = File(entry: entry, bytes: nil, edited: nil, onlineOnly: true)
            try commit(state)
        } else {
            state.files[key] = File(entry: entry, bytes: id, edited: edit ? date : nil, pageID: pageID)
            try commit(state, writing: (id, content))
        }
    }

    private func cached(_ call: NoodletStoreCall) throws -> NoodletValue {
        let state = try load(), path = call.path ?? "", key = call.isPersonal ? "p" : "s"
        if call.operation == "list" || call.operation == "personalList" {
            guard state.listed?.contains(key) == true else { throw Self.needsConnection }
            return .entries(state.files.filter { $0.key.hasPrefix(key + path) }.values.map(\.entry).sorted { $0.path < $1.path })
        }
        guard let file = state.files[key + path] else {
            guard state.listed?.contains(key) == true else { throw Self.needsConnection }
            return .null
        }
        guard let id = file.bytes else { throw AppletError("This file needs a connection.") }
        return .text(try Data(contentsOf: blob(id)).base64EncodedString())
    }

    func perform(_ call: NoodletStoreCall, using link: NoodletDataLink) async throws -> NoodletValue {
        let online = try await link.connected()
        try expire()
        let state = try load()
        guard !call.isPersonal || state.personal else { throw AppletError("Personal storage is unavailable.") }
        let path = call.path ?? "", scope = call.isPersonal ? "p" : "s", key = scope + path
        let list = call.operation == "list" || call.operation == "personalList"
        if !list { try NoodletPath.validate(path) }
        let known = state.listed?.contains(scope) == true
        let available = state.files[key].map { $0.bytes != nil } ?? known
        if call.isWrite {
            guard known || state.files[key]?.bytes != nil else { throw Self.needsConnection }
            let data = try bytes(call.data)
            if state.safe && available && fits(state, key: key, size: data.count) {
                try replace(key, path: path, data: call.data, edit: true, pageID: call.pageID)
                if online { Task { await resume(using: link) } }
                return .bool(true)
            }
            // Never queue a blind overwrite. Legacy Hubs and files outside
            // the offline budget require a successful direct write.
            guard online, state.files[key]?.edited == nil else {
                throw known ? AppletError("This save needs a connection.") : Self.needsConnection
            }
            let result = try await link.send(call)
            if result == .bool(true), try load().files[key] == state.files[key] {
                try replace(key, path: path, data: call.data, edit: false)
            }
            return result
        }
        // Only openings, reconnects and real Hub events refresh hits. A page
        // re-reading in response to a notice cannot start a notification loop.
        if !online || (list ? known : available) { return try cached(call) }
        if list || (state.files[key] == nil && !known) {
            _ = try await listing(personal: call.isPersonal, using: link)
            let updated = try load()
            if list || updated.files[key] == nil { return try cached(call) }
        }
        return try await read(path, personal: call.isPersonal, using: link).value
    }

    private func read(_ path: String, personal: Bool, using link: NoodletDataLink) async throws -> (value: NoodletValue, changed: Bool) {
        try NoodletPath.validate(path)
        let key = (personal ? "p" : "s") + path
        let call = NoodletStoreCall(operation: personal ? "personalRead" : "read", path: path)
        let previous = try load().files[key]
        if previous?.edited != nil { return (try cached(call), false) }
        let answer = try await link.send(call)
        guard try load().files[key] == previous else { return (try cached(call), false) }
        switch answer {
        case .text(let data):
            if let id = previous?.bytes, try Data(contentsOf: blob(id)).base64EncodedString() == data { return (answer, false) }
            try replace(key, path: path, data: data, edit: false)
        case .null:
            try replace(key, path: path, data: nil, edit: false)
        default: throw AppletError("Unexpected file data.")
        }
        return (answer, previous != nil || answer != .null)
    }

    /// Always request the whole list. A prefix, a timeout or a transport error
    /// can never make a missing file safe to initialise.
    private func listing(personal: Bool, using link: NoodletDataLink) async throws -> Bool {
        let scope = personal ? "p" : "s"
        let state = try load()
        let answer = try await link.send(.init(operation: personal ? "personalList" : "list"))
        let entries: [NoodletEntry]
        switch answer {
        case .entries(let files): entries = files
        case .names([]): entries = []
        default: throw AppletError("Unexpected file list.")
        }
        var current = try load()
        let names = Set(entries.map { scope + $0.path })
        for (name, file) in current.files where name.hasPrefix(scope) && !names.contains(name) &&
            file.edited == nil && state.files[name] == file { current.files.removeValue(forKey: name) }
        // Reserve space for downloaded files first. The stable path order
        // makes the same selection if a large directory is listed again.
        let retained = current.files.filter { $0.key.hasPrefix(scope) && $0.value.bytes != nil }
        var count = retained.count
        var total = retained.values.reduce(0) { $0 + $1.entry.size }
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            try NoodletPath.validate(entry.path)
            guard entry.size >= 0 else { throw AppletError("Unexpected file size.") }
            let name = scope + entry.path
            guard current.files[name]?.edited == nil, current.files[name] == state.files[name] else { continue }
            // Keep the last actual bytes until a new read succeeds. Their size
            // is what counts against the download budget.
            if current.files[name]?.bytes == nil {
                let fits = count < Self.maxFiles && entry.size <= Self.maxBytes - total && entry.size <= NoodletStoreCall.fileLimit
                if fits { count += 1; total += entry.size }
                current.files[name] = File(entry: entry, bytes: nil, edited: nil, onlineOnly: !fits)
            }
        }
        let changed = current.files != index?.files
        if changed || current.listed?.contains(scope) != true {
            current.listed = (current.listed ?? []).union([scope])
            try commit(current)
        }
        return changed
    }

    /// Warm both stores on every opening and reconnect. A notice can narrow
    /// this to a single path, including a file that did not previously exist.
    @discardableResult
    func refresh(path: String? = nil, personal: Bool? = nil, writer: UUID? = nil, using link: NoodletDataLink) async -> Bool {
        guard let state = try? load(), (try? await link.connected()) == true else { return false }
        if let path, let personal {
            // Each window gets its own event even if a sibling already updated
            // the shared cache. An event can also arrive before the save reply.
            let key = (personal ? "p" : "s") + path
            if let file = state.files[key], file.edited != nil { return writer != nil && file.pageID == writer }
            guard (try? await read(path, personal: personal, using: link)) != nil,
                  let current = try? load() else { return false }
            return current.files[key]?.edited == nil
        }
        var changed = false
        for own in state.personal ? [false, true] : [false] {
            guard !Task.isCancelled, (try? await link.connected()) == true else { return changed }
            do {
                if try await listing(personal: own, using: link) { changed = true }
                let scope = own ? "p" : "s"
                let files = try load().files.filter { $0.key.hasPrefix(scope) }
                for (key, file) in files.sorted(by: { $0.key < $1.key }) where file.edited == nil {
                    guard !Task.isCancelled else { return changed }
                    guard file.entry.size >= 0, file.entry.size <= NoodletStoreCall.fileLimit,
                          try fits(load(), key: key, size: file.entry.size) else { continue }
                    if try await read(file.entry.path, personal: own, using: link).changed { changed = true }
                }
            } catch { continue }
        }
        return changed
    }

    /// One drain per item. A failed path stays queued without blocking unrelated files.
    /// New writes and reconnects during a drain request one more pass.
    func resume(using link: NoodletDataLink) async {
        next = link
        if draining {
            await withCheckedContinuation { waitingForDrain.append($0) }
            return
        }
        draining = true
        defer {
            draining = false
            for waiter in waitingForDrain { waiter.resume() }
            waitingForDrain.removeAll()
        }
        while let link = next {
            next = nil
            do {
                try expire()
                let pending = try load().files.filter { $0.value.edited != nil }
                guard !pending.isEmpty, try await link.connected() else { continue }
                let item = try await link.session().noodlet
                guard item.noodletID == link.id else { continue }
                try granted(item)
                guard item.replaySafeWrites == true else { continue }
                for (key, file) in pending {
                    do { try await deliver(key, file, using: link) }
                    catch {
                        try? expire()
                        if let index, index.files[key] == file, !(error is CancellationError),
                           (error as? LinkError)?.isUnreachable != true {
                            problem = error.localizedDescription
                            notify(index)
                        }
                    }
                }
            } catch { continue }
        }
    }

    private func deliver(_ key: String, _ file: File, using link: NoodletDataLink) async throws {
        try expire()
        guard let id = file.bytes, let edited = file.edited, try load().files[key] == file else { return }
        let personal = key.hasPrefix("p"), path = file.entry.path
        var write = NoodletStoreCall(operation: personal ? "personalWrite" : "write", path: path,
                                     data: try Data(contentsOf: blob(id)).base64EncodedString(), writeID: id)
        write.pageID = file.pageID
        let result = try await link.send(write, edited: edited, now: now)
        var state = try load()
        guard state.files[key] == file else { return }
        if result == .bool(true) {
            state.files[key]?.edited = nil
            state.files[key]?.pageID = nil
            try commit(state)
        } else if result == .text("overtaken") {
            let winner = try await link.send(.init(operation: personal ? "personalRead" : "read", path: path))
            guard try load().files[key] == file else { return }
            switch winner {
            case .text(let data): try replace(key, path: path, data: data, edit: false)
            case .null: try replace(key, path: path, data: nil, edit: false)
            default: throw AppletError("Unexpected file data.")
            }
        }
    }
}
