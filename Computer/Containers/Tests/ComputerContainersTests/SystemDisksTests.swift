// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerContainers
import Foundation
import XCTest

/// A computer's system disk is only ever read, so computers made from the same image share one unpacked copy:
/// the second and later computers get theirs in moments instead of unpacking the image again.
final class SystemDisksTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SystemDisksTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func computerDisk(_ name: String) -> URL { root.appendingPathComponent(name).appendingPathComponent("Base.ext4") }

    func testAnImageIsUnpackedOnceForEveryComputerMadeFromIt() async throws {
        let disks = SystemDisks(folder: root.appendingPathComponent("Systems"))
        var unpacked = 0
        for name in ["First", "Second"] {
            try FileManager.default.createDirectory(at: computerDisk(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try await disks.place(digest: "sha256:abc", diskGiB: 8, at: computerDisk(name)) { disk in
                unpacked += 1
                try Data("system".utf8).write(to: disk)
            }
        }
        XCTAssertEqual(unpacked, 1)
        XCTAssertEqual(try Data(contentsOf: computerDisk("Second")), Data("system".utf8))
    }

    func testAnotherImageVersionOrSizeIsUnpackedAfresh() async throws {
        let disks = SystemDisks(folder: root.appendingPathComponent("Systems"))
        var unpacked: [String] = []
        for (name, digest, size) in [("A", "sha256:abc", 8), ("B", "sha256:def", 8), ("C", "sha256:abc", 16)] {
            try FileManager.default.createDirectory(at: computerDisk(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try await disks.place(digest: digest, diskGiB: size, at: computerDisk(name)) { disk in
                unpacked.append(name)
                try Data(name.utf8).write(to: disk)
            }
        }
        XCTAssertEqual(unpacked, ["A", "B", "C"])
    }

    func testAComputersDiskIsItsOwnCopy() async throws {
        let disks = SystemDisks(folder: root.appendingPathComponent("Systems"))
        for name in ["First", "Second"] {
            try FileManager.default.createDirectory(at: computerDisk(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try await disks.place(digest: "sha256:abc", diskGiB: 8, at: computerDisk(name)) { try Data("system".utf8).write(to: $0) }
        }
        try Data("changed".utf8).write(to: computerDisk("First"))
        try FileManager.default.removeItem(at: computerDisk("First"))
        XCTAssertEqual(try Data(contentsOf: computerDisk("Second")), Data("system".utf8))
    }

    func testAFailedUnpackLeavesNothingToShare() async throws {
        let disks = SystemDisks(folder: root.appendingPathComponent("Systems"))
        try FileManager.default.createDirectory(at: computerDisk("A").deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try await disks.place(digest: "sha256:abc", diskGiB: 8, at: computerDisk("A")) { disk in
                try Data("half".utf8).write(to: disk)
                throw CancellationError()
            }
            XCTFail("The unpack failed.")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: computerDisk("A").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Systems").path), [])
    }

    func testDisksOfImagesNoLongerCurrentAreForgotten() async throws {
        let disks = SystemDisks(folder: root.appendingPathComponent("Systems"))
        for (name, digest) in [("A", "sha256:old"), ("B", "sha256:new")] {
            try FileManager.default.createDirectory(at: computerDisk(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try await disks.place(digest: digest, diskGiB: 8, at: computerDisk(name)) { try Data(name.utf8).write(to: $0) }
        }
        disks.prune(keeping: ["sha256:new"])
        var unpacked: [String] = []
        for (name, digest) in [("C", "sha256:old"), ("D", "sha256:new")] {
            try FileManager.default.createDirectory(at: computerDisk(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try await disks.place(digest: digest, diskGiB: 8, at: computerDisk(name)) { unpacked.append(name); try Data(name.utf8).write(to: $0) }
        }
        XCTAssertEqual(unpacked, ["C"])
        XCTAssertEqual(try Data(contentsOf: computerDisk("A")), Data("A".utf8), "A computer keeps its own disk.")
    }
}
