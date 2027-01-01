// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletRuntime
import Synchronization

/// The Hub has already authorised this opening. Only its grant may supply missing bytes.
struct NoodletDownload: Sendable {
    let cache: NoodletCache
    let session: LinkNoodletSession
    let opening: LinkNoodlet

    private static let active = Mutex<Set<String>>([])

    /// A cancelled predecessor may still be unwinding an awaited Hub request. It owns
    /// the checkpoint until its file handles and temporary directory have been closed.
    static func acquire(_ key: String, pause: @Sendable () async throws -> Void = {
        try await Task.sleep(for: .milliseconds(50))
    }) async throws {
        while true {
            try Task.checkCancellation()
            if active.withLock({ $0.insert(key).inserted }) { return }
            try await pause()
        }
    }

    static func release(_ key: String) { _ = active.withLock { $0.remove(key) } }

    /// Keep an open page's files available even when another window finishes updating.
    final class Lease: Sendable {
        fileprivate static let readers = Mutex<[String: Int]>([:])
        private let path: String

        init(_ root: URL) {
            path = root.path
            Self.readers.withLock { $0[path, default: 0] += 1 }
        }

        deinit {
            Self.readers.withLock {
                $0[path, default: 1] -= 1
                if $0[path] == 0 { $0.removeValue(forKey: path) }
            }
        }
    }

    /// Called only for entries removed from a successful Library listing.
    static func discard(_ id: UUID, from cache: NoodletCache) async throws {
        let folder = try NoodletPath.child(id.uuidString.lowercased(), in: cache.root)
        try await acquire(folder.path)
        defer { release(folder.path) }
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Run only after the page opens. A concurrent download owns all its inputs.
    /// Never retire a package that arrived since opening, or a newer installed copy.
    static func cleanup(_ cache: NoodletCache, id: UUID, playing: URL, before opened: Date) async {
        let key = playing.deletingLastPathComponent().path
        guard active.withLock({ $0.insert(key).inserted }) else { return }
        defer { release(key) }
        func modified(_ url: URL) -> Date? {
            try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        guard let current = modified(playing) else { return }
        for old in cache.revisions(id) where old.path != playing.path {
            guard !Task.isCancelled, let date = modified(old), date < min(opened, current),
                  Lease.readers.withLock({ $0[old.path] == nil }) else { continue }
            NoodletCache.removeRevision(old)
        }
    }

    private static let damaged = AppletError("The noodlet download was incomplete or damaged.")
    private var folder: URL { cache.root.appendingPathComponent(opening.noodletID.uuidString.lowercased()) }

    /// A retry must not pick up a different grant's files after a failed renewal.
    private func check() async throws {
        try Task.checkCancellation()
        let current = await session.noodlet
        guard current.noodletID == opening.noodletID, current.revision == opening.revision,
              current.indexDigest == opening.indexDigest else { throw AppletError("The noodlet changed. Open it again.") }
    }

    /// Only a Hub explicitly building the index gets a short grace period. Each
    /// refresh authorises the original source again and replaces the entire grant.
    func prepared(previous: URL?, preparing: @MainActor @Sendable () -> Void,
                  reopen: @Sendable () async throws -> LinkNoodletSession,
                  now: @Sendable () -> ContinuousClock.Instant = { .now },
                  pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> Self {
        try await check()
        guard let previous, opening.indexPending == true, opening.indexDigest == nil,
              opening.byteCount > NoodletIndex.maximumPart,
              FileManager.default.fileExists(atPath: previous.appendingPathComponent("noodlet.json").path),
              cache.downloaded(opening.noodletID, except: opening.revision) != nil else { return self }
        await preparing()
        let deadline = now() + .seconds(10)
        var latest = self
        var delay = Duration.milliseconds(100)
        while now() + delay <= deadline {
            try await pause(delay)
            try Task.checkCancellation()
            guard now() < deadline else { break }
            delay = min(delay * 2, .seconds(1))
            let fresh = try await reopen()
            let next = await fresh.noodlet
            try Task.checkCancellation()
            guard next.noodletID == opening.noodletID, next.revision == opening.revision else {
                throw AppletError("The noodlet changed. Open it again.")
            }
            latest = Self(cache: cache, session: fresh, opening: next)
            if next.indexDigest != nil || next.indexPending != true { break }
        }
        return latest
    }

    func package(previous: URL?, planned: @MainActor @Sendable (Int) -> Void,
                 progress: @escaping @Sendable (NoodletArrival) -> Void) async throws -> URL {
        try await check()
        let fm = FileManager.default
        let id = opening.noodletID, revision = opening.revision
        guard !revision.isEmpty, revision.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) }) else { throw Self.damaged }
        _ = try NoodletPath.child(id.uuidString.lowercased(), in: cache.root)
        let target = try NoodletPath.child(revision, in: folder)
        try await Self.acquire(folder.path)
        defer { Self.release(folder.path) }
        try await check()
        if fm.fileExists(atPath: target.path) {
            if let installed = await cache.installed(id, revision: revision) {
                // The Hub can roll back to an older revision already on disk.
                if previous != nil { try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path) }
                return installed.folder
            }
            try Task.checkCancellation()
            guard Lease.readers.withLock({ $0[target.path] == nil }) else { throw Self.damaged }
            NoodletCache.removeRevision(target)
        }

        // Another page might have retired the suggested copy before we acquired the writer.
        let previous = previous.flatMap { fm.fileExists(atPath: $0.appendingPathComponent("noodlet.json").path) ? $0 : nil }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let work = try NoodletPath.child(".assembling", in: folder)
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: work) }
        let digest = opening.indexDigest
        // An older Hub may temporarily lack the index. Keep a recent checkpoint in that
        // case, but never combine parts from different indexes.
        for name in try fm.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(".parts-") {
            let path = folder.appendingPathComponent(name)
            let modified = try? path.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if digest.map({ name != ".parts-" + $0 }) == true || (modified?.timeIntervalSinceNow ?? 0) < -7 * 86400 {
                try? fm.removeItem(at: path)
            }
        }

        let partial = try NoodletPath.child(".archive-" + revision, in: folder)
        let stamp = partial.appendingPathExtension("size")
        for name in try fm.contentsOfDirectory(atPath: folder.path)
            where name.hasPrefix(".archive-") && name != partial.lastPathComponent && name != stamp.lastPathComponent {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        var staged: (folder: URL, index: NoodletIndex)?
        var checkpoint: URL?
        if let previous, let digest, opening.byteCount > NoodletIndex.maximumPart,
           digest.utf8.count == 64, digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
            let parts = try NoodletPath.child(".parts-" + digest, in: folder)
            checkpoint = parts
            if let (index, size) = try await index(digest: digest, in: parts) {
                for attempt in 0...1 {
                    let update = try NoodletUpdate(index: index, previous: previous, parts: parts)
                    let bytes = update.bytes
                    // Leave room for the extra round trips when the archive would be almost as small.
                    let archive = opening.archiveBytes ?? opening.byteCount
                    guard bytes == 0 || (archive > 0 && bytes < archive - archive / 10 - size) else { break }
                    try await check()
                    await planned(bytes)
                    try await receive(update, total: bytes, progress: progress)
                    progress(.unpacking)
                    let output = work.appendingPathComponent(revision)
                    do {
                        staged = (output, try update.assemble(in: output))
                        break
                    } catch {
                        if error is CancellationError { throw error }
                        try await check()
                        try? fm.removeItem(at: output)
                        // A local file may have changed since publication. Rebuild the plan
                        // from disk once before falling back to the complete archive.
                        guard attempt == 0, update.usedSavedIndex else { break }
                        try? fm.removeItem(at: NoodletUpdate.indexURL(for: previous))
                    }
                }
            }
        }
        if staged == nil {
            let resuming = fm.fileExists(atPath: partial.path)
            for attempt in 0...1 {
                try await check()
                do {
                    let output = try await NoodletCache(root: work).package(
                        id, revision: revision, partial: partial, planned: { await planned($0) }, progress: progress
                    ) { offset in
                        try await check()
                        let piece = try await session.archive(from: offset)
                        try await check()
                        return piece
                    }
                    staged = (output, try NoodletUpdate.verify(output, revision: revision))
                    break
                } catch {
                    if error is CancellationError { throw error }
                    try await check()
                    // The same revision can be compressed differently on another Hub.
                    // Preserve interrupted transfers, restart a rejected prefix only once.
                    guard error is AppletError || error is DecodingError else { throw error }
                    try? fm.removeItem(at: partial)
                    try? fm.removeItem(at: stamp)
                    guard resuming && attempt == 0 else { throw error }
                    try fm.removeItem(at: work)
                }
            }
        }
        try await check()
        guard let staged else { throw Self.damaged }
        // Directory times from an extraction or clone need not reflect installation.
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.folder.path)
        try fm.moveItem(at: staged.folder, to: target)
        try? NoodletUpdate.saveIndex(staged.index, for: target)
        try? fm.removeItem(at: partial)
        try? fm.removeItem(at: stamp)
        if let checkpoint { try? fm.removeItem(at: checkpoint) }
        return target
    }

    private func index(digest: String, in parts: URL) async throws -> (NoodletIndex, Int)? {
        func verified(_ data: Data) throws -> NoodletIndex {
            try NoodletIndex.verified(data, digest: digest, revision: opening.revision, byteCount: opening.byteCount)
        }
        if let file = try? NoodletPath.open("index", in: parts) {
            defer { try? file.close() }
            if let data = try file.read(upToCount: NoodletUpdate.indexLimit), let manifest = try? verified(data) {
                return (manifest, 0)
            }
        }
        var data = Data(), total: Int?, failures = 0
        repeat {
            try await check()
            let page: (data: Data, total: Int)
            do { page = try await session.index(from: data.count) }
            catch let error as LinkError where error.message == LinkProtocol.unknownRequest { return nil }
            catch {
                try await check()
                guard !(error is CancellationError), failures < 2 else { throw error }
                failures += 1
                try await Task.sleep(for: .milliseconds(250 * failures))
                continue
            }
            failures = 0
            if data.isEmpty, page.total > NoodletUpdate.indexLimit { return nil }
            guard !page.data.isEmpty, page.data.count <= LinkProtocol.chunkSize,
                  page.total > data.count, page.data.count <= page.total - data.count,
                  total == nil || total == page.total else { throw Self.damaged }
            total = page.total
            data.append(page.data)
        } while data.count != total
        let manifest = try verified(data)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try data.write(to: NoodletPath.child("index", in: parts), options: .atomic)
        return (manifest, data.count)
    }

    /// Each reply can end in a partial unit. Only one such unit lives in memory and its
    /// unverified bytes are never checkpointed or counted toward completed progress.
    private func receive(_ update: NoodletUpdate, total: Int, progress: @Sendable (NoodletArrival) -> Void) async throws {
        var remaining = update.missing[...]
        var partial = Data(), received = 0, failures = 0
        while !remaining.isEmpty {
            try await check()
            var request: [LinkNoodletPart] = []
            var budget = LinkProtocol.chunkSize
            for part in remaining.prefix(LinkNoodletPartsRequest.maximumParts) {
                let offset = request.isEmpty ? partial.count : 0
                request.append(.init(id: part.sha256, offset: offset))
                budget -= part.byteCount - offset
                if budget <= 0 { break }
            }
            do {
                let slices = try await session.parts(request)
                try await check()
                guard !slices.isEmpty, slices.count <= request.count else { throw Self.damaged }
                var left = LinkProtocol.chunkSize
                for (i, slice) in slices.enumerated() {
                    guard let part = remaining.first, slice.id == part.sha256, slice.offset == partial.count,
                          !slice.data.isEmpty, slice.data.count <= left,
                          slice.data.count <= part.byteCount - partial.count else { throw Self.damaged }
                    left -= slice.data.count
                    partial.append(slice.data)
                    if partial.count < part.byteCount {
                        guard i == slices.count - 1 else { throw Self.damaged }
                        break
                    }
                    try update.save(partial, for: part)
                    partial = Data()
                    remaining = remaining.dropFirst()
                    received += part.byteCount
                    failures = 0
                    progress(.downloading(received: received, total: total))
                }
            } catch {
                if error is CancellationError { throw error }
                try await check()
                partial = Data()
                failures += 1
                guard failures <= 2 else { throw error }
                try await Task.sleep(for: .milliseconds(250 * failures))
            }
        }
    }
}

/// A downloaded page can start before the Hub answers. Its data still requires a
/// current grant for this exact item. Concurrent calls share the opening request.
@MainActor final class NoodletOpening {
    let id: UUID
    let manifest: NoodletManifest
    let installed: NoodletCache.Copy?
    private let open: @Sendable () async throws -> LinkNoodletSession
    /// Cached launches can use the Library without waiting for a network round trip.
    var openingGrant: LinkNoodlet? {
        get async { await current?.noodlet }
    }
    private var current: LinkNoodletSession?
    private var pending: Task<LinkNoodletSession, Error>?

    private init(id: UUID, manifest: NoodletManifest, installed: NoodletCache.Copy?, current: LinkNoodletSession?,
                 open: @escaping @Sendable () async throws -> LinkNoodletSession) {
        self.id = id
        self.manifest = manifest
        self.installed = installed
        self.current = current
        self.open = open
    }

    /// A card's URL alone never authorises an opening. The caller supplies the ID
    /// only if this pairing's last successful Library listing includes the item.
    static func ready(cache: NoodletCache, listed: UUID?,
                      open: @escaping @Sendable () async throws -> LinkNoodletSession) async throws -> NoodletOpening {
        if let listed, let copy = await cache.installed(listed) {
            return NoodletOpening(id: listed, manifest: copy.manifest, installed: copy, current: nil, open: open)
        }
        try Task.checkCancellation()
        let session = try await open()
        let item = await session.noodlet
        let manifest = try JSONDecoder().decode(NoodletManifest.self, from: item.manifest)
        return NoodletOpening(id: item.noodletID, manifest: manifest, installed: nil, current: session, open: open)
    }

    func session() async throws -> LinkNoodletSession {
        if let current { return current }
        if let pending { return try await pending.value }
        let task = Task { [open, id] in
            let session = try await open()
            guard await session.noodlet.noodletID == id else { throw AppletError("This card changed. Open it again.") }
            return session
        }
        pending = task
        defer { pending = nil }
        let session = try await task.value
        current = session
        return session
    }

    func download(cache: NoodletCache, progress: @escaping @Sendable (NoodletArrival) -> Void) async throws -> URL {
        let session = try await session()
        try Task.checkCancellation()
        let item = await session.noodlet
        guard item.noodletID == id else { throw AppletError("This card changed. Open it again.") }
        if let installed, installed.folder.lastPathComponent == item.revision { return installed.folder }
        let initial = NoodletDownload(cache: cache, session: session, opening: item)
        let transfer = try await initial.prepared(previous: installed?.folder, preparing: {}, reopen: open)
        return try await transfer.package(previous: installed?.folder, planned: { _ in }, progress: progress)
    }
}
