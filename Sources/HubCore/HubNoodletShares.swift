// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS) || os(Linux)
import AppletService
import Foundation
import HubWire
import NoodleCore

/// Copies run only on the recipient's device. No uploaded path, bot or owner is passed to
/// the local Applet. A single atomic catalog replacement makes each complete revision visible.
@MainActor final class HubNoodletShares {
    struct Copy: Codable, Sendable {
        let id: UUID
        let owner: UUID
        let ownerName: String
        let source: UUID
        var people: [UUID]?
        let revision: String
        let manifest: Data
        let hasControls: Bool
        let bytes: Int
        let packed: Int

        func permits(_ person: UUID) -> Bool {
            owner == person || people?.contains(person) != false
        }
    }

    private struct Upload {
        let id: UUID
        let total: Int
        let device: LinkPublicKey
        let folder: URL
        var offset = 0
        var touched: Date
        var timer: Task<Void, Never>?
    }

    private let access: HubAccess
    private let root: URL
    private let now: () -> Date
    private let files = FileManager.default
    private var catalog: URL { root.appendingPathComponent("Copies.json") }
    private var uploads: [UUID: Upload] = [:]
    private var publishing = Set<UUID>()
    private var readable = true
    private(set) var copies: [Copy] = []

    init(directory: URL, access: HubAccess, now: @escaping () -> Date) {
        self.access = access
        self.now = now
        root = directory.appendingPathComponent("SharedNoodlets")
        let staging = root.appendingPathComponent("Incoming")
        try? files.removeItem(at: staging)
        if files.fileExists(atPath: catalog.path) {
            do { copies = try JSONDecoder().decode([Copy].self, from: Data(contentsOf: catalog)) }
            catch { readable = false }
        }
    }

    func listing(for user: HubUser, admin: Bool = false) throws -> [LinkKeptNoodlet] {
        guard readable else { throw LinkError("Cannot read the shared noodlet catalog.") }
        guard !admin || user.isAdmin else { throw LinkError("Only a Hub admin can list all shares.") }
        return copies.compactMap { copy in
            guard admin || copy.permits(user.id) else { return nil }
            var item = LinkKeptNoodlet(id: copy.id, manifest: copy.manifest, hasControls: copy.hasControls)
            let mine = copy.owner == user.id
            let name = access.users.first { $0.id == copy.owner }?.name ?? copy.ownerName
            item.share = .init(ownerID: copy.owner, ownerName: name, sourceID: copy.source,
                               isOwner: mine, people: mine ? copy.people : nil)
            return item
        }
    }

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
    private func archive(_ copy: Copy) -> URL { folder(copy.id).appendingPathComponent(copy.revision) }
    func open(_ copy: Copy) throws -> FileHandle { try FileHandle(forReadingFrom: archive(copy)) }

    func visible(_ id: UUID, to user: UUID) -> Copy? {
        copies.first { $0.id == id && $0.permits(user) }
    }

    private func save(_ next: [Copy]) throws {
        guard readable else { throw LinkError("Cannot read the shared noodlet catalog.") }
        try AtomicFile.write(JSONEncoder().encode(next), to: catalog)
        copies = next
    }

    private func audience(_ people: [UUID]?, owner: UUID, allowOwnerOnly: Bool = false) throws -> [UUID]? {
        guard let people else { return nil }
        let others = Set(access.users.map(\.id)).subtracting([owner])
        guard allowOwnerOnly || !people.isEmpty, people.count <= others.count, Set(people).count == people.count,
              others.isSuperset(of: people) else { throw LinkError("Choose other people on this Hub.") }
        return people
    }

    func setPeople(_ people: [UUID]?, id: UUID, user: HubUser) throws {
        guard let i = copies.firstIndex(where: { $0.id == id && $0.owner == user.id })
        else { throw LinkError("You cannot share this noodlet.") }
        let removingOnly = !access.acceptsNoodlets
        if removingOnly && !LinkNoodletSharing.narrows(people, from: copies[i].people) {
            throw LinkError("Sharing is off on this Hub. You can only remove people.")
        }
        var next = copies
        next[i].people = try audience(people, owner: user.id, allowOwnerOnly: removingOnly)
        try save(next)
    }

    func withdraw(_ id: UUID, user: HubUser) throws {
        guard let copy = copies.first(where: { $0.id == id }), copy.owner == user.id || user.isAdmin else {
            throw LinkError("You cannot withdraw this noodlet.")
        }
        try save(copies.filter { $0.id != id })
        try? files.removeItem(at: folder(id))
    }

    private func discard(_ user: UUID) {
        guard let upload = uploads.removeValue(forKey: user) else { return }
        upload.timer?.cancel()
        try? files.removeItem(at: upload.folder)
    }

    func disconnected(_ key: LinkPublicKey) {
        for (user, upload) in uploads where upload.device == key { discard(user) }
    }

    private func allowed(_ user: UUID) throws -> HubUser {
        guard readable, access.acceptsNoodlets,
              let current = access.users.first(where: { $0.id == user && !$0.isSuspended }),
              access.offers(.noodlets, to: current) else { throw LinkError("This Hub isn’t accepting noodlets.") }
        return current
    }

    /// One temporary file per sender. Only the final validated piece can publish anything.
    func receive(_ piece: LinkNoodletUpload, user: UUID, device: LinkPublicKey) async throws -> Bool {
        _ = try allowed(user)
        guard !publishing.contains(user) else { throw LinkError("Wait for the current upload to finish.") }
        if let current = uploads[user] {
            // A cancelled picker can restart without dropping the device's connection. A late
            // piece from the old transfer or another device cannot evict its replacement.
            if now().timeIntervalSince(current.touched) >= 300 ||
                (current.device == device && piece.offset == 0 && current.id != piece.id) {
                discard(user)
            }
        }
        guard piece.total > 0, piece.total <= LinkNoodletUpload.maximumBytes, !piece.data.isEmpty,
              piece.data.count <= LinkProtocol.chunkSize else {
            if uploads[user]?.device == device && uploads[user]?.id == piece.id { discard(user) }
            throw LinkError("Send up to 48 MiB in ordered pieces.")
        }
        if uploads[user] == nil && piece.offset == 0 {
            let url = root.appendingPathComponent("Incoming/\(UUID())")
            try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            uploads[user] = Upload(id: piece.id, total: piece.total, device: device, folder: url, touched: now())
        }
        guard var upload = uploads[user], upload.id == piece.id, upload.device == device else {
            throw LinkError("Start a new upload when the current one ends.")
        }
        let url = upload.folder.appendingPathComponent("Upload")
        do {
            guard upload.offset == piece.offset, piece.total == upload.total, piece.data.count <= piece.total - upload.offset
            else { throw LinkError("The upload arrived out of order. Start again.") }
            if upload.offset == 0 { try piece.data.write(to: url, options: .withoutOverwriting) }
            else {
                let file = try FileHandle(forWritingTo: url)
                defer { try? file.close() }
                guard try file.seekToEnd() == UInt64(upload.offset) else { throw LinkError("Incomplete upload.") }
                try file.write(contentsOf: piece.data)
            }
        } catch { discard(user); throw error }
        upload.offset += piece.data.count
        upload.timer?.cancel()
        if upload.offset < piece.total {
            upload.touched = now()
            upload.timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.discard(user)
            }
            uploads[user] = upload
            return false
        }

        uploads[user] = nil
        publishing.insert(user)
        let stage = upload.folder
        defer { publishing.remove(user); try? files.removeItem(at: stage) }
        let existing = copies.filter { $0.owner == user }
        let ready = try await Task.detached {
            try Self.prepare(url, in: stage, existing: existing)
        }.value
        let owner = try allowed(user)
        let prior = existing.first { $0.source == ready.source }
        guard prior?.id == copies.first(where: { $0.owner == user && $0.source == ready.source })?.id else {
            throw LinkError("The owner or administrator withdrew the copy during upload.")
        }
        try commit(ready, in: stage, owner: owner)
        return true
    }

    private struct Prepared: Sendable {
        let source: UUID
        let people: [UUID]?
        let manifest: Data
        let controls: Bool
        let revision: String
        let bytes: Int
        let packed: Int
        let seed: Int
    }

    nonisolated private static func prepare(_ file: URL, in stage: URL, existing: [Copy]) throws -> Prepared {
        let incoming = try JSONDecoder().decode(LinkNoodletShare.self, from: Data(contentsOf: file, options: .mappedIfSafe))
        let updating = existing.contains { $0.source == incoming.sourceID }
        if !updating && incoming.people?.isEmpty == true {
            throw LinkError("This shared copy no longer exists. Share the noodlet again to create a new copy.")
        }
        let seed = updating ? [:] : incoming.sharedData ?? [:]
        let bytes = incoming.files.values.reduce(0) { $0 + $1.count }
        let saved = seed.values.reduce(0) { $0 + $1.count }
        guard bytes + saved <= LinkNoodletShare.maximumBytes, incoming.files.count + seed.count <= 4096,
              seed.values.allSatisfy({ $0.count <= NoodletStoreCall.fileLimit }) else {
            throw LinkError("Send at most 4,096 files and 48 MiB. Each data file must fit in 16 MiB.")
        }
        let package = stage.appendingPathComponent("Copy." + AppletBuildIdentity.current.fileExtension)
        try materialize(incoming.files, in: package)
        let checked = try NoodletPackage(url: package)
        guard checked.manifest.isPrivate != true else { throw LinkError("Remove Private before sharing this noodlet.") }
        let names = try checked.names()
        guard names.count == incoming.files.count else { throw LinkError("Send regular package files only.") }
        let archive = stage.appendingPathComponent("Archive")
        try NoodletArchive.write(names, from: checked.url, to: archive)
        try materialize(seed, in: stage.appendingPathComponent("Data/Shared"))
        // Devices verify the unpacked file index, independent of the host's compression.
        let revision = try NoodletIndex(files: names.map { try NoodletIndex.file($0, in: checked.url) }).revision
        guard let packed = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw LinkError("The archive is incomplete.")
        }
        return Prepared(source: incoming.sourceID, people: incoming.people, manifest: try JSONEncoder().encode(checked.manifest),
                        controls: checked.manifest.controls != nil, revision: revision,
                        bytes: bytes, packed: packed, seed: saved)
    }

    /// The wire carries only bytes. Build both trees in a fresh private directory and reject
    /// aliases even on case-sensitive hosts, since a recipient may not use one.
    nonisolated private static func materialize(_ tree: [String: Data], in root: URL) throws {
        var names = [String: String]()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, bytes) in tree {
            let child = try NoodletPath.child(path, in: root)
            guard !path.contains(":"), path.split(separator: "/").count <= 64 else { throw LinkError("Invalid file name.") }
            var prefix = ""
            for component in path.split(separator: "/") {
                prefix += "/" + component
                let key = prefix.folding(options: .caseInsensitive, locale: nil)
                guard names[key] == nil || names[key] == prefix else { throw LinkError("Duplicate file name.") }
                names[key] = prefix
            }
            try FileManager.default.createDirectory(at: child.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: child, options: .withoutOverwriting)
        }
    }

    private func limit(_ owner: UUID) -> Int {
        let plan = access.users.first { $0.id == owner }?.plan
        return min(256 << 20, access.plans.first { $0.id == plan }?.noodletByteLimit ?? Int.max)
    }

    private func data(_ id: UUID) -> URL { folder(id).appendingPathComponent("Data") }

    private func commit(_ ready: Prepared, in stage: URL, owner: HubUser) throws {
        let mine = copies.filter { $0.owner == owner.id }
        let old = mine.first { $0.source == ready.source }
        guard old != nil || mine.count < 20 else { throw LinkError("You may share up to 20 noodlets.") }
        let used = try mine.reduce(0) { total, item in
            try total + item.bytes + AppletDataStore.usage(in: data(item.id)).bytes
        }
        guard used - (old?.bytes ?? 0) + ready.bytes + ready.seed <= limit(owner.id) else {
            throw LinkError("The shared noodlets exceed your storage limit.")
        }
        let people: [UUID]?
        if let old { people = old.people }
        else { people = try audience(ready.people, owner: owner.id) }
        let item = Copy(id: old?.id ?? UUID(), owner: owner.id, ownerName: owner.name, source: ready.source,
                        people: people, revision: ready.revision, manifest: ready.manifest,
                        hasControls: ready.controls, bytes: ready.bytes, packed: ready.packed)
        if old?.revision == item.revision { return }
        try files.createDirectory(at: folder(item.id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            if old == nil { try files.moveItem(at: stage.appendingPathComponent("Data"), to: data(item.id)) }
            let target = archive(item)
            if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
            try files.moveItem(at: stage.appendingPathComponent("Archive"), to: target)
            try save(copies.filter { $0.id != item.id } + [item])
        } catch {
            try? files.removeItem(at: old == nil ? folder(item.id) : archive(item))
            throw error
        }
        // Open grants retain a file descriptor for their own revision.
        if let old { try? files.removeItem(at: archive(old)) }
    }

    /// Secrets are entered afresh at the destination, reachable only by its owner.
    private struct Secrets: AppletSecretStorage {
        let file: URL
        func accounts() throws -> [String] { [] }
        func load(_ account: String) throws -> [String: String] {
            guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
            return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
        }
        func save(_ values: [String: String], account: String) throws {
            try AtomicFile.write(JSONEncoder().encode(values), to: file)
        }
    }

    func purge(_ id: UUID, slot: UUID) throws {
        let root = data(id)
        for path in ["Personal/\(slot)", "Receipts/\(slot)"] {
            let file = root.appendingPathComponent(path)
            if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
        }
    }

    func answer(_ call: NoodletStoreCall, copy: Copy, user: UUID, slot: UUID) async throws -> (value: NoodletValue, repeated: Bool) {
        let root = data(copy.id)
        let mine = copies.filter { $0.owner == copy.owner }
        let available = max(0, limit(copy.owner) - mine.reduce(0) { $0 + $1.bytes })
        let store = AppletDataStore(dataRoot: root.appendingPathComponent("Shared"), account: copy.id.uuidString,
                                    secrets: AppletSecrets(storage: Secrets(file: folder(copy.id).appendingPathComponent("Secrets.json"))),
                                    personalRoot: root.appendingPathComponent("Personal/\(slot)"), allowsSecrets: copy.owner == user)
        return try await store.perform(call, context: .init(storeID: slot, limit: available), usage: mine.map { data($0.id) })
    }
}
#endif
