// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import XCTest
@testable import AppletService

extension PackageTests {
    private func ready(_ indexes: NoodletIndexes, _ snapshot: NoodletChecksums.Snapshot) async throws -> NoodletIndexes.Reference {
        for _ in 0..<300 {
            if let reference = await indexes.reference(snapshot) { return reference }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw AppletError("Background index did not finish")
    }

    func testLargeIndexPagesUseByteOffsets() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let sample = try await NoodletChecksums(root: root).snapshot(package)
        let file = try XCTUnwrap(sample.files.first)
        // Thousands of identical small files need no additional reads to build their index.
        let many = (10000..<15000).map {
            NoodletChecksums.File(path: "tiles/\($0).png", stamp: file.stamp, digest: file.digest, reusable: true)
        }
        let expected = NoodletIndex(files: many.map { .init(path: $0.path, byteCount: $0.stamp.size, sha256: $0.digest) })
        let checked = NoodletChecksums.Snapshot(key: package.key, files: many, revision: expected.revision)
        let indexes = NoodletIndexes(root: root) { _ in XCTFail("Small file read twice") }
        await indexes.prepare(package, checked)
        let reference = try await ready(indexes, checked)
        var request = AppletRequest(.noodletUpdate)
        request.offset = 0
        let first = try await indexes.answer(request, for: reference)
        let prefix = try XCTUnwrap(first.data)
        XCTAssertEqual(prefix.count, 524288)
        request.offset = prefix.count
        let last = try await indexes.answer(request, for: reference)
        let bytes = prefix + (try XCTUnwrap(last.data))
        XCTAssertEqual(first.byteCount, bytes.count)
        XCTAssertEqual(last.byteCount, bytes.count)
        XCTAssertEqual(bytes, try expected.encoded())
        request.offset = bytes.count
        do { _ = try await indexes.answer(request, for: reference); XCTFail("Past end") } catch {}
    }

    func testPreviousIndexReusesSameContentUnderNewNames() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let source = package.url.appendingPathComponent("old.bin")
        try Data(repeating: 42, count: 1048577).write(to: source)
        let checksums = NoodletChecksums(root: root)
        let first = try await checksums.snapshot(package)
        let indexes = NoodletIndexes(root: root)
        await indexes.prepare(package, first)
        _ = try await ready(indexes, first)
        let renamed = package.url.appendingPathComponent("renamed.bin")
        try FileManager.default.moveItem(at: source, to: renamed)
        try FileManager.default.copyItem(at: renamed, to: source)
        let next = try await checksums.snapshot(package)
        let reloaded = NoodletIndexes(root: root) { _ in XCTFail("Rechunked unchanged content") }
        await reloaded.prepare(package, next)
        let reference = try await ready(reloaded, next)
        var page = AppletRequest(.noodletUpdate)
        page.offset = 0
        let result = try await reloaded.answer(page, for: reference)
        let index = try NoodletIndex.verified(XCTUnwrap(result.data), digest: reference.digest,
                                              revision: next.revision, byteCount: next.byteCount)
        let files = index.files.filter { !$0.parts.isEmpty }
        XCTAssertEqual(files.map(\.path), ["old.bin", "renamed.bin"])
        XCTAssertEqual(files.first?.parts, files.last?.parts)
    }

    func testJoinedOpeningKnowsAboutTheIndexBeforeTheFirstCallerCachesTheScan() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let indexes = NoodletIndexes(root: root)
        let cache = NoodletChecksums(root: root, indexes: indexes)
        let old = try await cache.snapshot(package, allowRefresh: false)
        _ = try await ready(indexes, old)
        try Data("edited".utf8).write(to: package.url.appendingPathComponent("index.html"))
        let scanned = expectation(description: "First caller has the edited files but has not cached them")
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        async let first = cache.snapshot(package, allowRefresh: false) {
            scanned.fulfill()
            for await _ in gate.stream { break }
        }
        await fulfillment(of: [scanned], timeout: 5)
        let joined = try await cache.snapshot(package, allowRefresh: false)
        let status = await indexes.status(joined)
        gate.continuation.finish()
        let result = try await first
        XCTAssertNotEqual(joined.revision, old.revision)
        XCTAssertEqual(joined.revision, result.revision)
        XCTAssertTrue(status.pending == true || status.reference != nil)
        _ = try await ready(indexes, joined)
    }

    func testBackgroundIndexCoalescesAndVerifiesSlices() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let url = package.url.appendingPathComponent("game.bin")
        let bytes = Data(repeating: 0, count: (1 << 20) + 1)
        try bytes.write(to: url)
        let snapshot = try await NoodletChecksums(root: root).snapshot(package)
        let started = expectation(description: "Only the large file needs chunking, once")
        let gate = DispatchSemaphore(value: 0)
        let indexes = NoodletIndexes(root: root) { path in
            XCTAssertEqual(path, "game.bin")
            started.fulfill()
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
        }
        await indexes.prepare(package, snapshot)
        await fulfillment(of: [started], timeout: 3)
        await indexes.prepare(package, snapshot)
        let early = await indexes.status(snapshot)
        XCTAssertNil(early.reference)
        XCTAssertEqual(early.pending, true)
        gate.signal()
        let reference = try await ready(indexes, snapshot)
        let readyStatus = await indexes.status(snapshot)
        XCTAssertNil(readyStatus.pending)
        let reloaded = NoodletIndexes(root: root) { _ in XCTFail("Already indexed") }
        await reloaded.prepare(package, snapshot)
        let persisted = try await ready(reloaded, snapshot)
        XCTAssertEqual(reference, persisted)
        var request = AppletRequest(.noodletUpdate)
        request.offset = 0
        let page = try await reloaded.answer(request, for: reference)
        let index = try NoodletIndex.verified(XCTUnwrap(page.data), digest: reference.digest,
                                              revision: snapshot.revision, byteCount: snapshot.byteCount)
        let units = try XCTUnwrap(index.files.first { $0.path == "game.bin" }).units
        XCTAssertEqual(units.map(\.byteCount), [1 << 20, 1])
        let first = try XCTUnwrap(units.first).sha256
        let last = try XCTUnwrap(units.last).sha256
        request.offset = nil
        request.partRequests = [.init(id: first, offset: 0), .init(id: last, offset: 0)]
        let half = try await reloaded.answer(request, for: reference)
        XCTAssertEqual(half.partSlices?.count, 1)
        XCTAssertEqual(half.partSlices?.first?.data, bytes.prefix(524288))
        request.partRequests = [.init(id: first, offset: 524289), .init(id: last, offset: 0)]
        let tail = try await reloaded.answer(request, for: reference)
        XCTAssertEqual(tail.partSlices?.map(\.offset), [524289, 0])
        XCTAssertEqual(tail.partSlices?.map { $0.data.count }, [524287, 1])
        for parts: [AppletPartRequest] in [
            [], [.init(id: last, offset: 1)], [.init(id: first, offset: -1)],
            [.init(id: "../other", offset: 0)], Array(repeating: .init(id: last, offset: 0), count: 129)
        ] {
            request.partRequests = parts
            do { _ = try await reloaded.answer(request, for: reference); XCTFail("Invalid request") } catch {}
        }
        try Data(repeating: 1, count: bytes.count).write(to: url)
        request.partRequests = [.init(id: first, offset: 0)]
        do { _ = try await reloaded.answer(request, for: reference); XCTFail("Changed source") } catch {}
        let changed = try await NoodletChecksums(root: root).snapshot(package)
        let newer = NoodletIndexes(root: root)
        await newer.prepare(package, snapshot)
        _ = try await ready(newer, snapshot)
        await newer.prepare(package, changed)
        let stale = await newer.reference(snapshot)
        _ = try await ready(newer, changed)
        XCTAssertNil(stale)
    }
}
