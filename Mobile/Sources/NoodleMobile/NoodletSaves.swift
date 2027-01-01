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
    let supportsPersonalStore: Bool
    let link: NoodletDataLink
    let saves: NoodletSaves?

    func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
        guard !call.isPersonal || supportsPersonalStore else { throw AppletError("Personal storage is unavailable.") }
        if let saves, call.operation != "secret" { return try await saves.perform(call, using: link) }
        return try await link.send(call)
    }
}

/// One writer per pairing, user and noodlet, shared by all its windows. A replacement
/// supersedes an earlier unsent save to the same file. Its UUID names immutable bytes
/// on disk and is the Hub's receipt key. Only the small index needs atomic replacement.
actor NoodletSaves {
    static let lifetime: TimeInterval = 30 * 24 * 3600
    struct Status: Equatable, Sendable {
        var problem: String?
        var waiting = false
        var expired = false
    }
    private struct File: Codable, Equatable {
        var entry: NoodletEntry
        var bytes: UUID?
        var edited: Date?
    }
    private struct Index: Codable {
        var personal = false
        var safe = false
        var expired = false
        var files: [String: File] = [:]
    }
    private let folder: URL
    private var index: Index?
    private var revoked = false
    private var draining = false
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

    private func commit(_ state: Index, writing: (UUID, Data)? = nil) throws {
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

    func granted(_ item: LinkNoodlet) throws {
        var state = try load()
        let personal = item.personalStore == true, safe = item.replaySafeWrites == true
        if state.personal != personal || state.safe != safe {
            state.personal = personal
            state.safe = safe
            try commit(state)
        }
    }

    private func replace(_ key: String, path: String, data: String?, edit: Bool) throws {
        var state = try load()
        guard let data else {
            if state.files.removeValue(forKey: key) != nil { try commit(state) }
            return
        }
        let limit = NoodletStoreCall.fileLimit
        guard data.utf8.count <= (limit / 3 + 1) * 4, let bytes = Data(base64Encoded: data), bytes.count <= limit
        else { throw AppletError("Data must be base64 within 16 MiB.") }
        let date = now(), id = UUID()
        let entry = NoodletEntry(path: path, size: bytes.count, modified: date.ISO8601Format())
        state.files[key] = File(entry: entry, bytes: id, edited: edit ? date : nil)
        let scope = state.files.filter { $0.key.first == key.first }
        guard scope.count <= 1024, scope.values.reduce(0, { $0 + $1.entry.size }) <= 64 * 1_048_576
        else { throw AppletError("Offline storage holds up to 1,024 files and 64 MiB.") }
        try commit(state, writing: (id, bytes))
    }

    private func cached(_ call: NoodletStoreCall) throws -> NoodletValue {
        let state = try load(), path = call.path ?? "", key = call.isPersonal ? "p" : "s"
        if call.operation == "list" || call.operation == "personalList" {
            return .entries(state.files.filter { $0.key.hasPrefix(key + path) }.values.map(\.entry).sorted { $0.path < $1.path })
        }
        guard let file = state.files[key + path] else { return .null }
        guard let id = file.bytes else { throw AppletError("This file has not downloaded yet.") }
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
        if call.isWrite, state.safe {
            guard let data = call.data else { throw AppletError("Missing file data.") }
            try replace(key, path: path, data: data, edit: true)
            if online { Task { await resume(using: link) } }
            return .bool(true)
        }
        if call.isWrite {
            guard online, state.files[key]?.edited == nil else { throw AppletError("Connect to an updated Hub to save.") }
            let result = try await link.send(call)
            if result == .bool(true), try load().files[key] == state.files[key] {
                try? replace(key, path: path, data: call.data, edit: false)
            }
            return result
        }
        if !online || (!list && state.files[key]?.edited != nil) { return try cached(call) }
        let answer: NoodletValue
        do { answer = try await link.send(call) }
        catch let error as LinkError where error.isUnreachable { return try cached(call) }
        var current = try load()
        if list {
            let entries: [NoodletEntry]
            switch answer {
            case .entries(let files): entries = files
            case .names([]): entries = []
            default: throw AppletError("Unexpected file list.")
            }
            let names = Set(entries.map { scope + $0.path })
            for (name, file) in current.files where name.hasPrefix(key) && !names.contains(name) &&
                file.edited == nil && state.files[name] == file { current.files.removeValue(forKey: name) }
            for entry in entries {
                let name = scope + entry.path
                guard current.files[name]?.edited == nil, current.files[name] == state.files[name] else { continue }
                current.files[name] = File(entry: entry, bytes: current.files[name]?.bytes, edited: nil)
            }
            if current.files != index?.files { try commit(current) }
            return try cached(call)
        }
        guard current.files[key] == state.files[key] else { return try cached(call) }
        switch answer {
        case .text(let data): try? replace(key, path: path, data: data, edit: false)
        case .null: try replace(key, path: path, data: nil, edit: false)
        default: throw AppletError("Unexpected file data.")
        }
        return answer
    }

    /// Re-read files the page used before going offline. A remote notification
    /// can also narrow this to one path. perform checks for newer local edits
    /// both before issuing each read and when its answer arrives.
    func refresh(path: String? = nil, personal: Bool? = nil, using link: NoodletDataLink) async {
        guard let state = try? load() else { return }
        for (key, file) in state.files where file.edited == nil && file.bytes != nil {
            let own = key.hasPrefix("p")
            guard personal == nil || personal == own, path == nil || path == file.entry.path else { continue }
            guard !Task.isCancelled, (try? await link.connected()) == true else { return }
            _ = try? await perform(.init(operation: own ? "personalRead" : "read", path: file.entry.path), using: link)
        }
    }

    /// One drain per item. A failed path stays queued without blocking unrelated files.
    /// New writes and reconnects during a drain request one more pass.
    func resume(using link: NoodletDataLink) async {
        next = link
        guard !draining else { return }
        draining = true
        defer { draining = false }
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
        let write = NoodletStoreCall(operation: personal ? "personalWrite" : "write", path: path,
                                     data: try Data(contentsOf: blob(id)).base64EncodedString(), writeID: id)
        let result = try await link.send(write, edited: edited, now: now)
        var state = try load()
        guard state.files[key] == file else { return }
        if result == .bool(true) {
            state.files[key]?.edited = nil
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
