// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import NoodletFormat
import NoodletRuntime
import XCTest

final class RemoteTests: XCTestCase {
    /// Pieces as the Hub would get them.
    private actor Wire {
        var pieces: [(UUID, Int, Int, Data)] = []
        func take(_ id: UUID, _ offset: Int, _ total: Int, _ piece: Data) -> Data? {
            pieces.append((id, offset, total, piece))
            let whole = pieces.filter { $0.0 == id }.reduce(Data()) { $0 + $1.3 }
            guard whole.count == total, let call = try? JSONDecoder().decode(NoodletStoreCall.self, from: whole) else { return nil }
            return try? JSONEncoder().encode(NoodletValue.text(call.data ?? call.operation))
        }
    }

    /// A call too large for one request goes in pieces of one call, in order, and the last answers.
    func testALargeCallGoesInPieces() async throws {
        let wire = Wire()
        let store = RemoteNoodletStore { await wire.take($0, $1, $2, $3) }
        let text = String(repeating: "é", count: 700_000)
        let answer = try await store.perform(NoodletStoreCall(operation: "write", path: "a.txt", data: text))
        XCTAssertEqual(answer, .text(text))
        let pieces = await wire.pieces
        XCTAssertEqual(pieces.count, 3)
        XCTAssertEqual(Set(pieces.map(\.0)).count, 1)
        XCTAssertEqual(pieces.map(\.1), [0, RemoteNoodletStore.pieceSize, 2 * RemoteNoodletStore.pieceSize])
        XCTAssertTrue(pieces.allSatisfy { $0.3.count <= RemoteNoodletStore.pieceSize })
        let small = try await store.perform(NoodletStoreCall(operation: "read", path: "a.txt"))
        XCTAssertEqual(small, .text("read"))
    }

    /// When the other Mac lost track of a call partway, the whole call goes again from its first piece.
    func testACallStartsOverAfterItsAccessIsRenewed() async throws {
        let wire = Wire()
        let lost = Lost()
        let store = RemoteNoodletStore(send: { id, offset, total, piece in
            if offset > 0, await lost.once() { throw AppletError("forgotten") }
            return await wire.take(id, offset, total, piece)
        }, renew: { ($0 as? AppletError)?.message == "forgotten" })
        let text = String(repeating: "a", count: RemoteNoodletStore.pieceSize + 10)
        let answer = try await store.perform(NoodletStoreCall(operation: "write", path: "a.txt", data: text))
        XCTAssertEqual(answer, .text(text))
        let pieces = await wire.pieces
        XCTAssertEqual(pieces.map(\.1), [0, 0, RemoteNoodletStore.pieceSize])
        XCTAssertNotEqual(pieces[0].0, pieces[1].0, "the call went again under the id the other Mac lost")
        do {
            _ = try await RemoteNoodletStore(send: { _, _, _, _ in throw AppletError("gone") }, renew: { _ in false })
                .perform(NoodletStoreCall(operation: "read", path: "a.txt"))
            XCTFail("a failure that was not renewed was retried away")
        } catch { XCTAssertEqual((error as? AppletError)?.message, "gone") }
    }

    private actor Lost {
        var lost = false
        func once() -> Bool { defer { lost = true }; return !lost }
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private actor Offsets {
        var all: [Int] = []
        func add(_ offset: Int) { all.append(offset) }
    }

    /// A revision this device has is not fetched again; a new one is, and the old one goes.
    func testTheCacheFetchesEachRevisionOnce() async throws {
        let archive = try folder().appendingPathComponent("a")
        try NoodletArchive.write(entries: [("noodlet.json", Data("{}".utf8)), ("index.html", Data(repeating: 7, count: 300_000))], to: archive)
        let bytes = try Data(contentsOf: archive)
        let cache = NoodletCache(root: try folder())
        let id = UUID()
        let offsets = Offsets()
        let fetch: @Sendable (Int) async throws -> (Data, Int) = { offset in
            await offsets.add(offset)
            return (bytes.subdata(in: offset..<min(bytes.count, offset + 1000)), bytes.count)
        }
        let first = try await cache.package(id, revision: "abc1", fetch: fetch)
        XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("index.html")).count, 300_000)
        let count = await offsets.all.count
        XCTAssertGreaterThan(count, 0)
        _ = try await cache.package(id, revision: "abc1", fetch: fetch)
        let again = await offsets.all.count
        XCTAssertEqual(again, count, "fetched a revision it had")
        let second = try await cache.package(id, revision: "abc2", fetch: fetch)
        let later = await offsets.all.count
        XCTAssertGreaterThan(later, count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.appendingPathComponent("noodlet.json").path))
        do {
            _ = try await cache.package(id, revision: "../x", fetch: fetch)
            XCTFail("a revision named a path")
        } catch {}
    }

    /// While a new revision downloads, the one this device had can be played; it stays until the
    /// noodlet next opens, so the page reading it keeps its files.
    func testTheCacheKeepsTheRevisionItHadWhileANewOneArrives() async throws {
        let archive = try folder().appendingPathComponent("a")
        try NoodletArchive.write(entries: [("noodlet.json", Data("{}".utf8)), ("index.html", Data(repeating: 7, count: 3000))], to: archive)
        let bytes = try Data(contentsOf: archive)
        let cache = NoodletCache(root: try folder())
        let fetch: @Sendable (Int) async throws -> (Data, Int) = { (bytes.subdata(in: $0..<min(bytes.count, $0 + 100)), bytes.count) }
        let id = UUID()
        XCTAssertNil(cache.downloaded(id, except: "abc1"))
        let first = try await cache.package(id, revision: "abc1", fetch: fetch)
        XCTAssertNil(cache.downloaded(id, except: "abc1"), "offered the revision it was asked for")
        XCTAssertEqual(cache.downloaded(id, except: "abc2")?.standardizedFileURL, first.standardizedFileURL)
        let second = try await cache.package(id, revision: "abc2", keepingOthers: true, fetch: fetch)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appendingPathComponent("index.html").path))
        XCTAssertNil(cache.downloaded(id, except: "abc2"), "offered an older revision once the new one was in")
        _ = try await cache.package(id, revision: "abc2", fetch: fetch)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.appendingPathComponent("noodlet.json").path))
    }

    private final class Arrivals: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [NoodletArrival] = []
        var all: [NoodletArrival] { lock.withLock { seen } }
        func add(_ arrival: NoodletArrival) { lock.withLock { seen.append(arrival) } }
    }

    /// A noodlet on its way says it waits on the Hub, how much of it has arrived, then that it is
    /// unpacking; one this device already has arrives at once.
    func testTheCacheSaysHowFarANoodletHasArrived() async throws {
        let archive = try folder().appendingPathComponent("a")
        try NoodletArchive.write(entries: [("noodlet.json", Data("{}".utf8)), ("index.html", Data(repeating: 7, count: 3000))], to: archive)
        let bytes = try Data(contentsOf: archive)
        let cache = NoodletCache(root: try folder())
        let arrivals = Arrivals()
        let fetch: @Sendable (Int) async throws -> (Data, Int) = { (bytes.subdata(in: $0..<min(bytes.count, $0 + 100)), bytes.count) }
        let id = UUID()
        _ = try await cache.package(id, revision: "abc1", progress: arrivals.add, fetch: fetch)
        let seen = arrivals.all
        let received = stride(from: 100, through: bytes.count, by: 100).map { $0 } + (bytes.count % 100 == 0 ? [] : [bytes.count])
        XCTAssertEqual(seen, [.preparing] + received.map { .downloading(received: $0, total: bytes.count) } + [.unpacking])
        _ = try await cache.package(id, revision: "abc1", progress: arrivals.add, fetch: fetch)
        XCTAssertEqual(arrivals.all, seen, "a noodlet it had arrived again")
    }

    /// While the Hub is still packing the noodlet, its pieces come back empty and are asked for
    /// again, the device saying it waits on the Hub.
    func testTheCacheWaitsWhileTheHubPacksTheNoodlet() async throws {
        let archive = try folder().appendingPathComponent("a")
        try NoodletArchive.write(entries: [("noodlet.json", Data("{}".utf8)), ("index.html", Data(repeating: 7, count: 300))], to: archive)
        let bytes = try Data(contentsOf: archive)
        let offsets = Offsets()
        let arrivals = Arrivals()
        let fetch: @Sendable (Int) async throws -> (Data, Int) = { offset in
            await offsets.add(offset)
            guard await offsets.all.count > 2 else { return (Data(), 0) }
            return (bytes.subdata(in: offset..<bytes.count), bytes.count)
        }
        let package = try await NoodletCache(root: try folder()).package(UUID(), revision: "abc1", packingPause: .zero,
                                                                          progress: arrivals.add, fetch: fetch)
        XCTAssertEqual(try Data(contentsOf: package.appendingPathComponent("index.html")).count, 300)
        let asked = await offsets.all
        XCTAssertEqual(asked, [0, 0, 0])
        XCTAssertEqual(arrivals.all, [.preparing, .downloading(received: bytes.count, total: bytes.count), .unpacking])
    }

    /// A small new revision is waited for; a large one downloads while the one the device has plays.
    func testOnlyASmallNewRevisionIsWaitedFor() {
        XCTAssertTrue(NoodletCache.worthWaiting(for: 3_000_000))
        XCTAssertFalse(NoodletCache.worthWaiting(for: 80_000_000))
    }

    /// A piece that fails, as when the phone locks mid-download and its connection drops, is asked
    /// for again from where it stopped, keeping what had arrived.
    func testTheCacheTakesUpADownloadWhereItStopped() async throws {
        let archive = try folder().appendingPathComponent("a")
        // Bytes that do not compress, so the archive takes more than one piece.
        let page = Data((0..<3000).map { _ in UInt8.random(in: 0...255) })
        try NoodletArchive.write(entries: [("noodlet.json", Data("{}".utf8)), ("index.html", page)], to: archive)
        let bytes = try Data(contentsOf: archive)
        let offsets = Offsets()
        let failed = Arrivals()
        let fetch: @Sendable (Int) async throws -> (Data, Int) = { offset in
            await offsets.add(offset)
            if offset == 100, failed.all.isEmpty {
                failed.add(.unpacking)
                throw URLError(.networkConnectionLost)
            }
            return (bytes.subdata(in: offset..<min(bytes.count, offset + 100)), bytes.count)
        }
        let package = try await NoodletCache(root: try folder()).package(UUID(), revision: "abc1", fetch: fetch)
        XCTAssertEqual(try Data(contentsOf: package.appendingPathComponent("index.html")), page)
        let asked = await offsets.all
        XCTAssertEqual(Array(asked.prefix(3)), [0, 100, 100])
    }

    /// A download that keeps failing gives up after its tries, leaving nothing behind.
    func testTheCacheGivesUpOnADownloadThatKeepsFailing() async throws {
        let root = try folder()
        let offsets = Offsets()
        let fetch: @Sendable (Int) async throws -> (Data, Int) = { offset in
            await offsets.add(offset)
            throw URLError(.networkConnectionLost)
        }
        let id = UUID()
        do {
            _ = try await NoodletCache(root: root).package(id, revision: "abc1", pauses: [.zero, .zero], fetch: fetch)
            XCTFail("a download that kept failing finished")
        } catch {}
        let asked = await offsets.all
        XCTAssertEqual(asked, [0, 0, 0])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(id.uuidString.lowercased()).path), [])
    }

    /// Where the person ran a noodlet last is where it runs next time, for that noodlet alone.
    func testTheChoiceIsRememberedForEachNoodlet() throws {
        let suite = "NoodletPlaces." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let places = NoodletPlaces(defaults: defaults)
        let game = UUID(), viewer = UUID()
        XCTAssertNil(places.chosen(game))
        places.choose(.hub, for: game)
        XCTAssertEqual(places.chosen(game), .hub)
        XCTAssertNil(places.chosen(viewer))
        places.choose(.device, for: game)
        XCTAssertEqual(NoodletPlaces(defaults: defaults).chosen(game), .device)
    }
}
