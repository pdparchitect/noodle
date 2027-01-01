// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import AppletService

extension PackageTests {
    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        private var offset: TimeInterval = 60
        func add(_ name: String) { lock.withLock { paths.append(name) } }
        func take() -> [String] { lock.withLock { defer { paths = [] }; return paths } }
        func advance(by seconds: TimeInterval) { lock.withLock { offset += seconds } }
        func now() -> Date { lock.withLock { Date().addingTimeInterval(offset) } }
        func cache(_ root: URL) -> NoodletChecksums {
            NoodletChecksums(root: root, now: { self.now() }, reading: { self.add($0) })
        }
    }

    func testRememberedChecksumsSurviveRestartAndCorruption() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let reads = Reads()
        let first = try await reads.cache(root).snapshot(package)
        XCTAssertEqual(first.revision, package.revision)
        XCTAssertEqual(reads.take(), ["index.html", "noodlet.json"])
        guard first.files.allSatisfy(\.reusable) else { throw XCTSkip("This volume requires content reads.") }
        let second = try await reads.cache(root).snapshot(package)
        XCTAssertEqual(first.revision, second.revision)
        XCTAssertEqual(reads.take(), [])
        let record = root.appendingPathComponent("Checksums/\(package.key)")
        var damaged = try Data(contentsOf: record)
        damaged[0] ^= 1
        try damaged.write(to: record)
        let third = try await reads.cache(root).snapshot(package)
        XCTAssertEqual(third.revision, first.revision)
        XCTAssertEqual(reads.take(), ["index.html", "noodlet.json"])
    }

    func testOnlyChangedFilesAreReadAndTheRevisionMatches() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let reads = Reads(), cache = reads.cache(root)
        let first = try await cache.snapshot(package)
        guard first.files.allSatisfy(\.reusable) else { throw XCTSkip("This volume requires content reads.") }
        _ = reads.take()
        func check(_ expected: [String]) async throws {
            let snapshot = try await cache.snapshot(package)
            XCTAssertEqual(snapshot.revision, package.revision)
            XCTAssertEqual(reads.take(), expected)
        }
        try await check([])
        let file = package.url.appendingPathComponent("index.html")
        let date = try XCTUnwrap(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        try Data("other".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        try await check(["index.html"])
        let item = package.url.appendingPathComponent("a.bin"), moved = package.url.appendingPathComponent("b.bin")
        try Data([3]).write(to: item)
        try await check(["a.bin"])
        try FileManager.default.moveItem(at: item, to: moved)
        try await check(["b.bin"])
        try FileManager.default.removeItem(at: moved)
        try await check([])
        try Data("three".utf8).write(to: file, options: .atomic)
        try await check(["index.html"])
    }

    func testWholeSecondModificationTimeCanBeReusedButNotRestoredOverAnEdit() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let path = package.url.appendingPathComponent("index.html")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: path.path)
        let reads = Reads(), cache = reads.cache(root)
        let first = try await cache.snapshot(package)
        let original = try XCTUnwrap(first.files.first { $0.path == "index.html" })
        XCTAssertEqual(original.stamp.modifiedNS, 0)
        guard NoodletChecksums.reliableDevice(package.url) != nil, original.stamp.changedNS != 0 else {
            throw XCTSkip("This volume requires content reads.")
        }
        XCTAssertTrue(original.reusable)
        _ = reads.take()
        _ = try await cache.snapshot(package)
        XCTAssertFalse(reads.take().contains("index.html"))
        try Data("other".utf8).write(to: path)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: path.path)
        let result = try await cache.snapshot(package)
        XCTAssertTrue(reads.take().contains("index.html"))
        let changed = try XCTUnwrap(result.files.first { $0.path == "index.html" })
        XCTAssertEqual(changed.stamp.modifiedNS, 0)
        XCTAssertEqual(changed.stamp.modified, original.stamp.modified)
        XCTAssertEqual(changed.stamp.size, original.stamp.size)
        XCTAssertNotEqual(result.revision, first.revision)
        XCTAssertEqual(result.revision, package.revision)
    }

    func testOneSaveDuringTheReadIsRetried() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let reads = Reads()
        let cache = NoodletChecksums(root: root, reading: { name in
            if name == "index.html", reads.take().isEmpty {
                reads.add(name)
                try? Data("other".utf8).write(to: package.url.appendingPathComponent(name), options: .atomic)
            }
        })
        let current = try await cache.snapshot(package)
        XCTAssertEqual(current.revision, package.revision)
    }

    func testRecentReadsAreNotPromotedAndUnknownVolumesAlwaysRead() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let reads = Reads()
        reads.advance(by: -60)
        let cache = reads.cache(root)
        let first = try await cache.snapshot(package)
        XCTAssertTrue(first.files.allSatisfy { !$0.reusable })
        _ = reads.take()
        reads.advance(by: 60)
        _ = try await cache.snapshot(package)
        XCTAssertEqual(reads.take(), ["index.html", "noodlet.json"])
        let other = NoodletChecksums(root: root, now: { reads.now() }, reliable: { _ in nil }, reading: { reads.add($0) })
        for _ in 0..<2 {
            _ = try await other.snapshot(package)
            XCTAssertEqual(reads.take(), ["index.html", "noodlet.json"])
        }
    }

    func testAnEditDuringReadingIsNotPublished() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let cache = NoodletChecksums(root: root, reading: { name in
            if name == "index.html" { try? Data("new!!".utf8).write(to: package.url.appendingPathComponent(name), options: .atomic) }
        })
        do { _ = try await cache.snapshot(package); XCTFail("Accepted a substituted file") } catch is AppletError {}
        let result = try await NoodletChecksums(root: root).snapshot(package)
        XCTAssertEqual(result.revision, package.revision)
    }

    func testSimultaneousOpeningsShareEvenRecentReads() async throws {
        let root = try temporary()
        let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
        let reads = Reads()
        let entered = expectation(description: "Reading the first file")
        let release = DispatchSemaphore(value: 0)
        let cache = NoodletChecksums(root: root, reading: { name in
            reads.add(name)
            if name == "index.html" { entered.fulfill(); _ = release.wait(timeout: .now() + 5) }
        })
        async let first = cache.snapshot(package)
        await fulfillment(of: [entered], timeout: 5)
        let unblock = Task { try await Task.sleep(for: .milliseconds(50)); release.signal() }
        let second = try await cache.snapshot(package)
        _ = try await unblock.value
        let result = try await first
        XCTAssertEqual(result.revision, second.revision)
        XCTAssertEqual(reads.take(), ["index.html", "noodlet.json"])
    }
}

extension PackageTests {
    /// Opt in with NOODLET_REVISION_BENCHMARK=1. Uses one temporary GiB at a time.
    func testLargeNoodletRevisionTiming() async throws {
        guard ProcessInfo.processInfo.environment["NOODLET_REVISION_BENCHMARK"] == "1" else {
            throw XCTSkip("Set NOODLET_REVISION_BENCHMARK=1 to time the 1 GiB fixtures.")
        }
        let chunk = Data(repeating: 42, count: 256 * 1024)
        for many in [false, true] {
            let root = try temporary()
            defer { try? FileManager.default.removeItem(at: root) }
            let package = try NoodletPackage.install(files(), to: root.appendingPathComponent("Test.noodlet"))
            if many {
                for i in 0..<4096 { try chunk.write(to: package.url.appendingPathComponent("\(i).bin")) }
            } else {
                let file = package.url.appendingPathComponent("game.bin")
                try Data().write(to: file)
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                for _ in 0..<4096 { try handle.write(contentsOf: chunk) }
            }
            #if os(macOS) || os(Linux)
            if ProcessInfo.processInfo.environment["NOODLET_ZIP_FIXTURE"] == "1" {
                func run(_ tool: String, _ arguments: [String]) throws {
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
                    task.currentDirectoryURL = root
                    task.arguments = arguments
                    try task.run()
                    task.waitUntilExit()
                    guard task.terminationStatus == 0 else { throw AppletError("The zip fixture failed.") }
                }
                try run("zip", ["-q", "-X", "-0", "-r", "fixture.zip", "Test.noodlet"])
                try FileManager.default.removeItem(at: package.url)
                try run("unzip", ["-q", "fixture.zip"])
                try FileManager.default.removeItem(at: root.appendingPathComponent("fixture.zip"))
            }
            #endif
            try await Task.sleep(for: .seconds(2.1))
            var cache = NoodletChecksums(root: root)
            for mode in ["cold", "unchanged", "small edit", "reloaded"] {
                if mode == "small edit" { try Data("other".utf8).write(to: package.url.appendingPathComponent("index.html")) }
                if mode == "reloaded" { cache = NoodletChecksums(root: root) }
                let start = ContinuousClock.now
                let old = package.revision
                let size = try package.names().reduce(0) {
                    $0 + ((try? package.url.appendingPathComponent($1).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                let mid = ContinuousClock.now
                let result = try await cache.snapshot(package)
                let bytes = result.byteCount
                let end = ContinuousClock.now
                XCTAssertEqual(old, result.revision)
                XCTAssertEqual(size, bytes)
                print("1 GiB, \(many ? 4096 : 1) assets, \(mode), original \(mid - start), cached \(end - mid)")
            }
        }
    }
}
