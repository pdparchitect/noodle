// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import NoodletRuntime
import Synchronization
import Testing

@MainActor struct NoodletDownloadTests {
    /// An actual extracted package and its Hub, with short index pages and sliced parts.
    private actor Hub {
        let index: Data
        let parts: [String: Data]
        let archive: Data
        var opening: LinkNoodlet
        var requests: [LinkNoodletPart] = []
        var pages = 0, archives = 0
        var archiveOffsets: [Int] = []
        var initialSize: Int?
        var damageArchive = false

        func interruptArchive(reported: Int, damaged: Bool) {
            initialSize = reported
            damageArchive = damaged
        }

        func continueArchive() { initialSize = nil; opening.grant = UUID() }
        func changeRevision() { opening.revision = "different" }
        func pending(_ value: Bool?) {
            opening.indexPending = value
            opening.indexDigest = value == false ? NoodletIndex.sha256(index) : nil
            opening.grant = UUID()
        }
        var corrupt = 0
        var stopAfter: Int?
        var rollOver = false

        init(_ opening: LinkNoodlet, index: Data, parts: [String: Data], archive: Data) {
            self.opening = opening
            self.index = index
            self.parts = parts
            self.archive = archive
        }

        func configure(corrupt: Int = 0, stopAfter: Int? = nil, old: Bool = false, rollOver: Bool = false) {
            self.corrupt = corrupt
            self.stopAfter = stopAfter
            self.rollOver = rollOver
            opening.grant = UUID()
            if old { opening.indexDigest = nil }
        }

        func answer(_ request: LinkRequest) throws -> LinkResponse {
            switch request {
            case .ownNoodlet: opening.grant = UUID(); return .noodlet(opening)
            case .noodletIndex(let page):
                pages += 1
                let end = min(index.count, page.offset + 211)
                return .chunk(data: index.subdata(in: page.offset..<end), total: index.count)
            case .noodletParts(let batch):
                if rollOver {
                    opening.revision = "newer"
                    throw LinkError(LinkProtocol.noodletForgotten)
                }
                guard batch.grant == opening.grant else { throw LinkError(LinkProtocol.noodletForgotten) }
                if let stopAfter, requests.count >= stopAfter { throw CancellationError() }
                var slices: [LinkNoodletSlice] = [], left = LinkProtocol.chunkSize
                for item in batch.parts {
                    guard let data = parts[item.id] else { throw AppletError("Unexpected part") }
                    requests.append(item)
                    var bytes = data.subdata(in: item.offset..<min(data.count, item.offset + left))
                    if corrupt > 0 { bytes[0] ^= 1; corrupt -= 1 }
                    slices.append(.init(id: item.id, offset: item.offset, data: bytes))
                    left -= bytes.count
                    if left == 0 || stopAfter != nil { break }
                }
                return .noodletSlices(slices)
            case .noodletArchive(_, let offset):
                if let initialSize {
                    guard offset == 0 else { throw CancellationError() }
                    archiveOffsets.append(offset)
                    var first = archive.prefix(64)
                    if damageArchive { first[0] = 255 }
                    return .chunk(data: first, total: initialSize)
                }
                archiveOffsets.append(offset)
                archives += 1
                return .chunk(data: archive.subdata(in: offset..<min(archive.count, offset + LinkProtocol.chunkSize)), total: archive.count)
            default: throw AppletError("Unexpected request")
            }
        }
    }

    @Test func reopenWaitsForThePreviousWriterAndCancellationDoesNotTakeItsSlot() async throws {
        let key = UUID().uuidString
        try await NoodletDownload.acquire(key)
        defer { NoodletDownload.release(key) }
        var cancelled = false
        do { try await NoodletDownload.acquire(key) { throw CancellationError() } }
        catch is CancellationError { cancelled = true }
        #expect(cancelled)
        let waited = Mutex(false)
        try await NoodletDownload.acquire(key) {
            waited.withLock { $0 = true }
            NoodletDownload.release(key)
        }
        let didWait = waited.withLock { $0 }
        #expect(didWait)
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID()
        var folder: URL { root.appendingPathComponent(id.uuidString.lowercased()) }
        var previous: URL { folder.appendingPathComponent("old") }
        let hub: Hub
        let index: NoodletIndex
        let changed: Int

        init(packed: Int? = nil, small: Bool = false, movedOnly: Bool = false) throws {
            let manifest = try JSONEncoder().encode(NoodletManifest(title: "Summit"))
            var asset = Data(repeating: 5, count: small ? 100 : 4 * NoodletIndex.maximumPart)
            let old = ["noodlet.json": manifest, "index.html": Data("old".utf8), "deleted": Data([0]), "mountain": asset]
            if !movedOnly { asset[asset.count / 2] = 42 }
            let new = ["noodlet.json": manifest, "index.html": Data((movedOnly ? "old" : "changed").utf8),
                       "renamed/asset": asset, "empty": Data()]
            let latest = root.appendingPathComponent("latest")
            let installed = root.appendingPathComponent(id.uuidString.lowercased()).appendingPathComponent("old")
            for (base, contents) in [(installed, old), (latest, new)] {
                for (name, data) in contents {
                    let url = base.appendingPathComponent(name)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: url)
                }
            }
            let known = try Set(old.keys.flatMap { try NoodletIndex.file($0, in: installed).units.map(\.sha256) })
            index = try NoodletIndex(files: new.keys.sorted().map { try NoodletIndex.file($0, in: latest) })
            var missing: [String: Data] = [:]
            for file in index.files {
                var offset = 0
                for part in file.units {
                    if !known.contains(part.sha256) { missing[part.sha256] = new[file.path]!.subdata(in: offset..<(offset + part.byteCount)) }
                    offset += part.byteCount
                }
            }
            changed = missing.values.reduce(0) { $0 + $1.count }
            let data = try index.encoded()
            let path = root.appendingPathComponent("archive")
            try NoodletArchive.write(new.keys.sorted(), from: latest, to: path)
            let opening = LinkNoodlet(grant: UUID(), noodletID: id, revision: index.revision,
                                      byteCount: new.values.reduce(0) { $0 + $1.count }, manifest: manifest,
                                      indexDigest: NoodletIndex.sha256(data), archiveBytes: packed)
            hub = try Hub(opening, index: data, parts: missing, archive: Data(contentsOf: path))
        }

        func download() async throws -> NoodletDownload {
            let session = try await LinkNoodletSession.open(.own(.noodlet(id))) { try await hub.answer($0) }
            return await NoodletDownload(cache: NoodletCache(root: root), session: session, opening: session.noodlet)
        }

        func close() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func installedLaunchNeedsNoHubAndAnUnlistedHintCannotOpenIt() async throws {
        let f = try Fixture(small: true)
        defer { f.close() }
        let cache = NoodletCache(root: f.root)
        let calls = Mutex(0)
        let offline: @Sendable () async throws -> LinkNoodletSession = {
            calls.withLock { $0 += 1 }
            throw LinkError("Offline", isUnreachable: true)
        }
        let first = try await NoodletOpening.ready(cache: cache, listed: f.id, open: offline)
        let count = calls.withLock { $0 }
        #expect(count == 0 && first.installed?.folder.path == f.previous.path)
        var offlineFailures = 0
        do { _ = try await first.download(cache: cache, progress: { _ in }) }
        catch let error as LinkError where error.isUnreachable { offlineFailures += 1 }
        do { _ = try await NoodletOpening.ready(cache: cache, listed: nil, open: offline) }
        catch let error as LinkError where error.isUnreachable { offlineFailures += 1 }
        let again = try await NoodletOpening.ready(cache: cache, listed: f.id, open: offline)
        #expect(offlineFailures == 2 && again.installed?.folder.path == f.previous.path)
        try await NoodletDownload.discard(f.id, from: cache)
        let deleted = await cache.installed(f.id)
        #expect(deleted == nil)
    }

    @Test func backgroundUpdateOnlyChangesTheNextOpening() async throws {
        let f = try Fixture(small: true)
        defer { f.close() }
        let cache = NoodletCache(root: f.root)
        let session = try await f.download().session
        let first = try await NoodletOpening.ready(cache: cache, listed: f.id) { session }
        let next = try await first.download(cache: cache, progress: { _ in })
        let second = try await NoodletOpening.ready(cache: cache, listed: f.id) { throw CancellationError() }
        #expect(first.installed?.folder.path == f.previous.path)
        #expect(second.installed?.folder.path == next.path)
        let before = try Data(contentsOf: f.previous.appendingPathComponent("index.html"))
        let after = try Data(contentsOf: next.appendingPathComponent("index.html"))
        #expect(before == Data("old".utf8) && after == Data("changed".utf8))
    }

    @Test func updateAndPageShareOneOpeningAfterAConnectionFailure() async throws {
        let f = try Fixture(small: true)
        defer { f.close() }
        let cache = NoodletCache(root: f.root)
        let session = try await f.download().session
        let calls = Mutex(0)
        let opening = try await NoodletOpening.ready(cache: cache, listed: f.id) {
            let count = calls.withLock { n in n += 1; return n }
            if count == 1 { throw LinkError("Offline", isUnreachable: true) }
            await Task.yield()
            return session
        }
        do { _ = try await opening.session() } catch let error as LinkError where error.isUnreachable {}
        async let page = opening.session()
        async let update = opening.download(cache: cache, progress: { _ in })
        let (grant, next) = try await (page, update)
        let count = calls.withLock { $0 }
        #expect(grant === session && count == 2 && next.lastPathComponent == f.index.revision)
    }

    @Test func evictedEntryNeedsARealDownload() async throws {
        let f = try Fixture(small: true)
        defer { f.close() }
        let cache = NoodletCache(root: f.root)
        let download = try await f.download()
        let installed = try await download.package(previous: nil, planned: { _ in }, progress: { _ in })
        try FileManager.default.removeItem(at: installed.appendingPathComponent("index.html"))
        try FileManager.default.removeItem(at: f.previous)
        let opening = try await NoodletOpening.ready(cache: cache, listed: f.id) { download.session }
        #expect(opening.installed == nil)
        let restored = try await opening.download(cache: cache, progress: { _ in })
        try NoodletUpdate.verify(restored, revision: f.index.revision)
    }

    @Test func aChangedCardCannotGiveTheRunningPageAnotherItemsGrant() async throws {
        let first = try Fixture(small: true), other = try Fixture(small: true)
        defer { first.close(); other.close() }
        let cache = NoodletCache(root: first.root)
        let session = try await other.download().session
        let opening = try await NoodletOpening.ready(cache: cache, listed: first.id) { session }
        var rejected = false
        do { _ = try await opening.session() } catch is AppletError { rejected = true }
        #expect(rejected && cache.revisions(other.id).isEmpty)
    }

    @Test func renamedAndDeletedFilesAndEmptyFiles() async throws {
        let f = try Fixture(movedOnly: true)
        defer { f.close() }
        var planned = -1
        let output = try await f.download().package(previous: f.previous, planned: { planned = $0 }, progress: { _ in })
        let requests = await f.hub.requests, archives = await f.hub.archives
        #expect(requests.isEmpty && archives == 0 && planned == 0)
        #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("deleted").path))
        try NoodletUpdate.verify(output, revision: f.index.revision)
        try Data([1]).write(to: output.appendingPathComponent("renamed/asset"))
        let old = try Data(contentsOf: f.previous.appendingPathComponent("mountain"))
        #expect(old.count == 4 * NoodletIndex.maximumPart)
    }

    @Test func interruptedThenResumedWithNewGrantAndCorruptReply() async throws {
        let f = try Fixture()
        defer { f.close() }
        await f.hub.configure(stopAfter: 1)
        var planned = -1, stopped = false
        do { _ = try await f.download().package(previous: f.previous, planned: { planned = $0 }, progress: { _ in }) }
        catch is CancellationError { stopped = true }
        #expect(stopped && planned == f.changed)
        #expect(!FileManager.default.fileExists(atPath: f.folder.appendingPathComponent(f.index.revision).path))
        let pages = await f.hub.pages
        let session = try await f.download()
        await f.hub.configure(corrupt: 1)
        let arrivals = Mutex<[NoodletArrival]>([])
        let output = try await session.package(previous: f.previous, planned: { planned = $0 }, progress: { next in
            arrivals.withLock { $0.append(next) }
        })
        let requests = await f.hub.requests, again = await f.hub.pages
        #expect(pages > 1 && pages == again)
        #expect(requests.filter { $0.id == requests[0].id }.count == 1)
        #expect(requests.filter { $0.offset == 0 }.count >= 3)
        #expect(planned == f.changed - "changed".utf8.count)
        let progress = arrivals.withLock { $0 }
        #expect(progress.contains(.downloading(received: planned, total: planned)))
        #expect(progress.last == .unpacking)
        try NoodletUpdate.verify(output, revision: f.index.revision)
        let cached = try await f.download().package(previous: nil, planned: { _ in planned = -2 }, progress: { _ in })
        #expect(cached.path == output.path && planned >= 0)
    }

    @Test func changedGrantNeverPublishesAndPersistentDamageFails() async throws {
        for changed in [true, false] {
            let f = try Fixture()
            defer { f.close() }
            await f.hub.configure(corrupt: 10, rollOver: changed)
            var rejected = false
            do { _ = try await f.download().package(previous: f.previous, planned: { _ in }, progress: { _ in }) }
            catch { rejected = true }
            #expect(rejected)
            #expect(!FileManager.default.fileExists(atPath: f.folder.appendingPathComponent(f.index.revision).path))
            #expect(FileManager.default.fileExists(atPath: f.previous.appendingPathComponent("mountain").path))
        }
    }

    @Test func archivesForFirstDownloadSmallPackagesOldHubsAndCheaperArchives() async throws {
        for mode in 0..<4 {
            let f = try Fixture(packed: mode == 3 ? 100 : nil, small: mode == 1)
            defer { f.close() }
            if mode == 2 { await f.hub.configure(old: true) }
            let result = try await f.download().package(previous: mode == 0 ? nil : f.previous, planned: { _ in }, progress: { _ in })
            let calls = await f.hub.archives, requests = await f.hub.requests
            #expect(calls > 0 && requests.isEmpty)
            try NoodletUpdate.verify(result, revision: f.index.revision)
        }
    }

    @Test func damagedCheckpointsAreReplacedAndUnrelatedStagingIsRemoved() async throws {
        let f = try Fixture()
        defer { f.close() }
        let fm = FileManager.default
        let stale = f.folder.appendingPathComponent(".parts-different")
        try fm.createDirectory(at: stale, withIntermediateDirectories: true)
        let digest = NoodletIndex.sha256(try f.index.encoded())
        let stage = f.folder.appendingPathComponent(".parts-" + digest)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let replacement = NoodletIndex.sha256(Data("changed".utf8))
        for path in ["index", replacement] { try Data([42]).write(to: stage.appendingPathComponent(path)) }
        var planned = -1
        let output = try await f.download().package(previous: f.previous, planned: { planned = $0 }, progress: { _ in })
        #expect(planned == f.changed)
        #expect(!fm.fileExists(atPath: stale.path) && !fm.fileExists(atPath: stage.path))
        try NoodletUpdate.verify(output, revision: f.index.revision)
    }

    @Test func stagingCannotFollowASymlink() async throws {
        let f = try Fixture()
        defer { f.close() }
        let output = f.folder.appendingPathComponent(".assembling")
        try FileManager.default.createSymbolicLink(at: output, withDestinationURL: f.previous)
        var rejected = false
        do { _ = try await f.download().package(previous: f.previous, planned: { _ in }, progress: { _ in }) }
        catch { rejected = true }
        #expect(rejected)
        #expect(FileManager.default.fileExists(atPath: f.previous.appendingPathComponent("mountain").path))
    }

    @Test func verifiedIndexIsKeptOutsideThePublishedPackage() async throws {
        let f = try Fixture()
        defer { f.close() }
        let output = try await f.download().package(previous: f.previous, planned: { _ in }, progress: { _ in })
        let saved = NoodletUpdate.savedIndex(for: output)
        #expect(saved == f.index)
        // A damaged index is ignored. Re-indexing the files still finds all the content.
        try Data([42]).write(to: NoodletUpdate.indexURL(for: output))
        #expect(NoodletUpdate.savedIndex(for: output) == nil)
        let update = try NoodletUpdate(index: f.index, previous: output, parts: f.folder.appendingPathComponent(".parts"))
        #expect(update.bytes == 0)
        try NoodletUpdate.verify(output, revision: f.index.revision)
    }

    @Test func staleIndexCannotMakeAChangedLocalFileAuthoritative() async throws {
        let f = try Fixture(movedOnly: true)
        defer { f.close() }
        let paths = ["deleted", "index.html", "mountain", "noodlet.json"]
        let old = try NoodletIndex(files: paths.map { try NoodletIndex.file($0, in: f.previous) })
        let installed = f.folder.appendingPathComponent(old.revision)
        try FileManager.default.moveItem(at: f.previous, to: installed)
        try NoodletUpdate.saveIndex(old, for: installed)
        let file = try FileHandle(forWritingTo: installed.appendingPathComponent("mountain"))
        try file.write(contentsOf: Data([8]))
        try file.close()
        let output = try await f.download().package(previous: installed, planned: { _ in }, progress: { _ in })
        try NoodletUpdate.verify(output, revision: f.index.revision)
        #expect(NoodletUpdate.savedIndex(for: installed) == nil)
        let archives = await f.hub.archives
        #expect(archives == 0)
        #expect(FileManager.default.fileExists(atPath: installed.path))
        let web = f.folder.appendingPathComponent(".web")
        try Data([7]).write(to: web)
        try NoodletUpdate.saveIndex(old, for: installed)
        _ = try await NoodletCache(root: f.root).package(f.id, revision: f.index.revision) { _ in throw AppletError("Cache miss") }
        #expect(!FileManager.default.fileExists(atPath: NoodletUpdate.indexURL(for: installed).path))
        #expect(FileManager.default.fileExists(atPath: web.path))
        #expect(NoodletUpdate.savedIndex(for: output) != nil)
    }

    @Test func interruptedArchiveContinuesOnlyWhenItStillMatches() async throws {
        for mode in 0..<3 {
            let f = try Fixture(small: true)
            defer { f.close() }
            let size = f.hub.archive.count
            await f.hub.interruptArchive(reported: mode == 1 ? size + 5 : size, damaged: mode == 2)
            var stopped = false
            do { _ = try await f.download().package(previous: nil, planned: { _ in }, progress: { _ in }) }
            catch is CancellationError { stopped = true }
            #expect(stopped)
            await f.hub.continueArchive()
            var planned = -1
            let output = try await f.download().package(previous: nil, planned: { planned = $0 }, progress: { _ in })
            let offsets = await f.hub.archiveOffsets
            #expect(offsets.prefix(2).elementsEqual([0, 64]))
            #expect(offsets.last == (mode == 0 ? 64 : 0))
            #expect(planned == (mode == 0 ? size - 64 : size))
            try NoodletUpdate.verify(output, revision: f.index.revision)
        }
    }

    @Test func completeArchiveOfAnotherRevisionCannotReplaceTheInstalledCopy() async throws {
        let f = try Fixture(small: true)
        defer { f.close() }
        await f.hub.changeRevision()
        var refused = false
        do { _ = try await f.download().package(previous: f.previous, planned: { _ in }, progress: { _ in }) }
        catch { refused = true }
        #expect(refused)
        #expect(!FileManager.default.fileExists(atPath: f.folder.appendingPathComponent("different").path))
        #expect(FileManager.default.fileExists(atPath: f.previous.appendingPathComponent("mountain").path))
    }

    @Test func preparedManifestMustMatchTheHubOpening() async throws {
        let f = try Fixture()
        defer { f.close() }
        let cache = NoodletCache(root: f.root)
        let copies = await cache.readAhead(f.id)
        let manifest = NoodletManifest(title: "Summit")
        #expect(copies.count == 1)
        let copy = copies[0]
        #expect(copy.matches(f.id, revision: "old", manifest: manifest))
        #expect(!copy.matches(UUID(), revision: "old", manifest: manifest))
        #expect(!copy.matches(f.id, revision: "new", manifest: manifest))
        #expect(!copy.matches(f.id, revision: "old", manifest: NoodletManifest(title: "Different")))
        let unknown = await cache.readAhead(nil)
        #expect(unknown.isEmpty)
    }

    @Test func cleanupLeavesRunningAndLaterRevisionsAndCheckpointsAlone() async throws {
        let f = try Fixture()
        defer { f.close() }
        let cache = NoodletCache(root: f.root)
        let fm = FileManager.default
        let old = f.previous, current = f.folder.appendingPathComponent("current")
        let stage = f.folder.appendingPathComponent(".parts-keep")
        try fm.copyItem(at: old, to: current)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        let newer = f.folder.appendingPathComponent("later")
        try fm.copyItem(at: old, to: newer)
        let opened = Date()
        try fm.setAttributes([.modificationDate: opened.addingTimeInterval(-20)], ofItemAtPath: old.path)
        try fm.setAttributes([.modificationDate: opened.addingTimeInterval(-10)], ofItemAtPath: current.path)
        try fm.setAttributes([.modificationDate: opened.addingTimeInterval(10)], ofItemAtPath: newer.path)
        var lease: NoodletDownload.Lease? = .init(old)
        await NoodletDownload.cleanup(cache, id: f.id, playing: current, before: opened)
        #expect(lease != nil && fm.fileExists(atPath: old.path))
        lease = nil
        await NoodletDownload.cleanup(cache, id: f.id, playing: current, before: opened)
        #expect(!fm.fileExists(atPath: old.path))
        for path in [stage, current, newer] { #expect(fm.fileExists(atPath: path.path)) }
    }

    @Test func waitOnlyForAnExplicitlyPendingUpdateAndUseTheNewGrant() async throws {
        for mode in 0..<6 {
            let f = try Fixture()
            defer { f.close() }
            await f.hub.pending(mode == 3 ? nil : true)
            let initial = try await f.download()
            let id = f.id
            if mode == 4 {
                try FileManager.default.copyItem(at: f.previous, to: f.folder.appendingPathComponent(f.index.revision))
            }
            let ticks = Mutex<[Duration]>([])
            let start = ContinuousClock.now
            var preparing = false, refused = false
            do {
                let refreshed = try await initial.prepared(previous: mode == 2 ? nil : f.previous, preparing: {
                    preparing = true
                }, reopen: {
                    if mode == 0 { await f.hub.pending(false) }
                    if mode == 5 { await f.hub.changeRevision() }
                    return try await LinkNoodletSession.open(.own(.noodlet(id))) { try await f.hub.answer($0) }
                }, now: { start + ticks.withLock { $0.reduce(.zero, +) } },
                   pause: { delay in ticks.withLock { $0.append(delay) } })
                if mode <= 1 {
                    #expect(refreshed.opening.grant != initial.opening.grant)
                    let result = try await refreshed.package(previous: f.previous, planned: { _ in }, progress: { _ in })
                    try NoodletUpdate.verify(result, revision: f.index.revision)
                    let archives = await f.hub.archives
                    #expect((archives > 0) == (mode == 1))
                }
            } catch { refused = true }
            #expect(refused == (mode == 5))
            #expect(preparing == (mode <= 1 || mode == 5))
            let waits = ticks.withLock { $0 }
            if mode == 1 {
                #expect(waits.prefix(4).elementsEqual([100, 200, 400, 800].map { Duration.milliseconds($0) }))
                #expect(waits.dropFirst(4).allSatisfy { $0 == .seconds(1) })
                let total = waits.reduce(Duration.zero, +)
                #expect(total >= .seconds(9) && total <= .seconds(10))
            } else {
                #expect(waits == (mode == 0 || mode == 5 ? [.milliseconds(100)] : []))
            }
        }
    }

    @Test func cancelledRefreshCannotLaunch() async throws {
        let f = try Fixture()
        defer { f.close() }
        await f.hub.pending(true)
        let initial = try await f.download()
        let task = Task {
            try await initial.prepared(previous: f.previous, preparing: {}, reopen: {
                withUnsafeCurrentTask { $0?.cancel() }
                return initial.session
            }, pause: { _ in })
        }
        var cancelled = false
        do { _ = try await task.value }
        catch is CancellationError { cancelled = true }
        #expect(cancelled)
    }
}
