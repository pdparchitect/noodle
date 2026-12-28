// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import AppKit
import SwiftUI
import ComputerCore
import Containerization
import ContainerizationEXT4
import ContainerizationOCI
import CryptoKit
import SystemPackage
@testable import ComputerEngine
@testable import NoodleComputer

final class StorageMaintenanceTests: XCTestCase {
    private func fixture() throws -> ComputerLibrary {
        try ComputerLibrary(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    private func write(_ path: String, in library: ComputerLibrary, text: String = "preserve me") throws {
        let file = library.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func testOnlyPreviewedInstallerCachesAreRemoved() async throws {
        let library = try fixture()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let cached = "Runtime/Linux Images/" + String(repeating: "a", count: 64) + ".iso"
        try write(cached, in: library)
        try write(cached + ".json", in: library)
        let preserved = ["Runtime/initfs-0.43.0.ext4", "Runtime/unknown.ext4", "Runtime/Linux Images/user.iso",
                         "Computers/example/Layers/current/Upper.ext4", "Computers/example/Layers/previous/Upper.ext4",
                         "Computers/example/Disk.img", "Staging/unfinished/Disk.img"]
        for path in preserved { try write(path, in: library) }
        let preview = try await StorageMaintenance.inspect(library: library)
        XCTAssertGreaterThan(preview.freeBytes, 0)
        XCTAssertEqual(preview.obsoleteFiles.count, 2)
        XCTAssertGreaterThan(preview.computerBytes, 0)
        _ = try await StorageMaintenance.clean(library: library, preview: preview)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(cached).path))
        for path in preserved {
            XCTAssertEqual(try String(contentsOf: library.root.appendingPathComponent(path), encoding: .utf8), "preserve me")
        }
        let after = try await StorageMaintenance.inspect(library: library)
        XCTAssertFalse(after.canClean)
    }

    func testClonedDisksAreCountedOnce() async throws {
        let library = try fixture()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let original = library.root.appendingPathComponent("Computers/a/Disk.img")
        let copy = library.root.appendingPathComponent("Computers/b/Disk.img")
        let unrelated = library.root.appendingPathComponent("Computers/c/Disk.img")
        for file in [original, copy, unrelated] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let megabyte = 1_048_576
        try Data((0..<8 * megabyte).map { _ in UInt8.random(in: 0...255) }).write(to: original)
        try Data((0..<megabyte).map { _ in UInt8.random(in: 0...255) }).write(to: unrelated)
        guard clonefile(original.path, copy.path, 0) == 0 else { throw XCTSkip("The temporary volume cannot clone files.") }
        // A booted copy diverges: 2 MB of its own, 6 MB still shared with the original.
        let handle = try FileHandle(forWritingTo: copy)
        try handle.write(contentsOf: Data((0..<2 * megabyte).map { _ in UInt8.random(in: 0...255) }))
        try handle.close()
        let report = try await StorageMaintenance.inspect(library: library)
        let slack = Int64(megabyte / 4)
        XCTAssertEqual(report.computerBytes, Int64(5 * megabyte), accuracy: slack, "2 MB each copy owns plus the unrelated 1 MB")
        XCTAssertEqual(report.sharedBytes, Int64(6 * megabyte), accuracy: slack)
    }

    func testStalePreviewRefusesDeletion() async throws {
        let library = try fixture()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let cached = "Runtime/Restore Images/" + String(repeating: "b", count: 64) + ".ipsw"
        try write(cached, in: library)
        let preview = try await StorageMaintenance.inspect(library: library)
        try write(cached, in: library, text: "newly replaced download")
        do {
            _ = try await StorageMaintenance.clean(library: library, preview: preview)
            XCTFail("A changed cache must require another preview")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed since the preview")) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(cached).path))
    }

    func testLinkedAndDanglingPathsAreRefused() async throws {
        let library = try fixture()
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: library.root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("external".utf8).write(to: outside.appendingPathComponent("private.txt"))
        let runtime = library.root.appendingPathComponent("Runtime")
        try FileManager.default.createSymbolicLink(at: runtime, withDestinationURL: outside)
        do { _ = try await StorageMaintenance.inspect(library: library); XCTFail("Linked runtime accepted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("linked path")) }
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("private.txt"), encoding: .utf8), "external")
        try FileManager.default.removeItem(at: runtime)
        try FileManager.default.createSymbolicLink(at: runtime, withDestinationURL: outside.appendingPathComponent("missing"))
        XCTAssertThrowsError(try StorageMaintenance.snapshot(at: runtime))
    }

    func testFreeingSpaceRemovesRecoveryCopiesAndTheirImages() async throws {
        let library = try fixture()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let imagePath = library.root.appendingPathComponent("Runtime/Images")
        let content = try LocalContentStore(path: imagePath.appendingPathComponent("content"))
        let images = try ImageStore(path: imagePath)
        func seed(_ reference: String) async throws -> String {
            let data = try JSONEncoder().encode(Index(manifests: [], annotations: ["test": reference]))
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try await content.ingest { directory in try data.write(to: directory.appendingPathComponent(hex)) }
            try await images.create(description: .init(reference: reference,
                descriptor: Descriptor(mediaType: MediaTypes.index, digest: "sha256:" + hex, size: Int64(data.count))))
            return "sha256:" + hex
        }
        let active = try await seed("example.com/active:old")
        let recovery = try await seed("example.com/recovery:old")
        _ = try await seed("example.com/unused:old")
        _ = try await seed(ContainerImages.initReference)
        var computer = ComputerTemplate.shell.makeComputer(name: "Kept")
        computer.imageReference = "example.com/active:latest"
        let directory = library.directory(for: computer.id)
        try FileManager.default.createDirectory(at: library.stagingDirectory(for: computer.id), withIntermediateDirectories: true)
        try library.commit(computer)
        let previous = ContainerDiskState(imageReference: "example.com/recovery:old", imageDigest: recovery)
        let state = ContainerDiskState(previousGeneration: previous.generation, imageReference: computer.imageReference, imageDigest: active)
        for generation in [previous, state] {
            for name in ["Base.ext4", "Upper.ext4", "Mount.ext4", "ImageConfig.json"] {
                let path = generation.directory(in: directory).appendingPathComponent(name)
                try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("disk".utf8).write(to: path)
            }
            try generation.activate(in: directory)
        }
        let preview = try await StorageMaintenance.inspect(library: library)
        XCTAssertEqual(preview.obsoleteImages, ["example.com/recovery:old", "example.com/unused:old"])
        XCTAssertEqual(preview.recoveryCopies, [.init(computer: computer.id, generation: previous.generation, active: state.generation)])
        XCTAssertGreaterThan(preview.reclaimableBytes, 0)
        XCTAssertLessThan(preview.reclaimableBytes(skipping: [computer.id]), preview.reclaimableBytes)
        // A running computer's disks are left alone when freeing from stopped computers only.
        _ = try await StorageMaintenance.clean(library: library, preview: preview, skipping: [computer.id])
        XCTAssertEqual(try ContainerDiskState.load(in: directory), state)
        XCTAssertTrue(FileManager.default.fileExists(atPath: previous.directory(in: directory).path))
        let stopped = try await StorageMaintenance.inspect(library: library)
        XCTAssertEqual(stopped.recoveryCopies, preview.recoveryCopies)
        _ = try await StorageMaintenance.clean(library: library, preview: stopped)
        let remaining = try await Set(images.list().map(\.reference))
        XCTAssertEqual(remaining, ["example.com/active:old", ContainerImages.initReference])
        let after = try ContainerDiskState.load(in: directory)
        XCTAssertEqual(after.generation, state.generation)
        XCTAssertNil(after.previousGeneration)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.directory(in: directory).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.directory(in: directory).appendingPathComponent("Upper.ext4").path))
        let cleaned = try await StorageMaintenance.inspect(library: library)
        XCTAssertTrue(cleaned.recoveryCopies.isEmpty)
        XCTAssertFalse(cleaned.canClean)
        // Corrupt metadata must retain every cached image and skip blob GC.
        try Data("invalid".utf8).write(to: directory.appendingPathComponent("ContainerDisk.json"))
        let unknown = try await StorageMaintenance.inspect(library: library)
        XCTAssertNil(unknown.protectedImages)
        XCTAssertTrue(unknown.obsoleteImages.isEmpty)
        XCTAssertTrue(unknown.recoveryCopies.isEmpty)
    }

    func testCompactionReturnsOnlyFreeBlocks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let disk = directory.appendingPathComponent("Upper.ext4")
        let megabyte = 1_048_576
        let kept = Data((0..<megabyte).map { _ in UInt8.random(in: 0...255) })
        let formatter = try EXT4.Formatter(FilePath(disk.path), minDiskSize: 64 * UInt64(megabyte), journal: .default)
        let stream = InputStream(data: kept)
        stream.open()
        try formatter.create(path: FilePath("/kept.bin"), mode: EXT4.Inode.Mode(.S_IFREG, 0o644), buf: stream)
        stream.close()
        try formatter.close()
        // A deleted file's blocks: free in ext4 but still holding data on the Mac.
        let handle = try FileHandle(forUpdating: disk)
        let free = try XCTUnwrap(DiskCompaction.freeRanges(handle.fileDescriptor, mounted: false))
        let target = try XCTUnwrap(free.last { $0.count >= 4 * megabyte })
        try handle.seek(toOffset: UInt64(target.lowerBound))
        try handle.write(contentsOf: Data((0..<4 * megabyte).map { _ in UInt8.random(in: 1...255) }))
        try handle.synchronize()
        try handle.close()
        XCTAssertGreaterThanOrEqual(try DiskCompaction.reclaimableBytes(at: disk), Int64(4 * megabyte))
        XCTAssertGreaterThanOrEqual(try DiskCompaction.compact(at: disk), Int64(4 * megabyte))
        XCTAssertEqual(try DiskCompaction.reclaimableBytes(at: disk), 0)
        let reader = try EXT4.EXT4Reader(blockDevice: FilePath(disk.path))
        var read = Data(count: kept.count)
        let count = try read.withUnsafeMutableBytes { try reader.readFile(at: FilePath("/kept.bin"), into: $0) }
        XCTAssertEqual(count, kept.count)
        XCTAssertEqual(read, kept)
    }

    func testCompactionSkipsDisksNeedingJournalRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let disk = directory.appendingPathComponent("Upper.ext4")
        try EXT4.Formatter(FilePath(disk.path), minDiskSize: 16 * 1_048_576, journal: .default).close()
        let handle = try FileHandle(forUpdating: disk)
        let free = try XCTUnwrap(DiskCompaction.freeRanges(handle.fileDescriptor, mounted: false))
        try handle.seek(toOffset: UInt64(try XCTUnwrap(free.last).lowerBound))
        try handle.write(contentsOf: Data(repeating: 0xAB, count: 65_536))
        // Set needs_recovery, as an unclean stop leaves it.
        try handle.seek(toOffset: 1024 + 0x60)
        var incompatible = try XCTUnwrap(handle.read(upToCount: 1))
        incompatible[0] |= 0x4
        try handle.seek(toOffset: 1024 + 0x60)
        try handle.write(contentsOf: incompatible)
        try handle.synchronize()
        try handle.close()
        XCTAssertEqual(try DiskCompaction.reclaimableBytes(at: disk), 0)
        XCTAssertGreaterThan(try DiskCompaction.reclaimableBytes(at: disk, estimate: true), 0)
        XCTAssertEqual(try DiskCompaction.compact(at: disk), 0)
    }

    @MainActor func testStorageControllerAndLayout() async throws {
        let library = try fixture()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let cached = "Runtime/Linux Images/" + String(repeating: "c", count: 64) + ".iso"
        try write(cached, in: library)
        let store = try ComputerStore(root: library.root)
        let preview = try await StorageMaintenance.inspect(library: library)
        store.storageReport = preview
        // The view takes its width from its host, as Settings gives it.
        let hosting = NSHostingView(rootView: StorageView(model: store).frame(width: 580).preferredColorScheme(.dark))
        let size = hosting.fittingSize
        XCTAssertEqual(size.width, 580, accuracy: 1)
        XCTAssertGreaterThan(size.height, 200)
        XCTAssertLessThan(size.height, 650)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: "/tmp/noodle-computer-storage-settings.png"))
        window.orderOut(nil)
        // Appearing runs the same automatic inspection as Settings. Wait for its
        // disabled-button state to clear before exercising the cleanup action.
        let deadline = Date().addingTimeInterval(3)
        while store.storageBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.storageBusy)
        store.cleanStorage(preview: preview)
        XCTAssertTrue(store.storageCleaning)
        await store.storageTask?.value
        XCTAssertFalse(store.storageCleaning)
        XCTAssertFalse(store.storageBusy)
        XCTAssertEqual(store.storageReport?.reclaimableBytes, 0)
        XCTAssertTrue(store.storageError?.contains("Freed") == true)
    }

    @MainActor func testMaintenanceBlocksRuntimeMutations() async throws {
        let library = try fixture()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let store = try ComputerStore(root: library.root)
        let session = ComputerSession(ComputerTemplate.shell.makeComputer(name: "Blocked"))
        store.storageCleaning = true
        await store.start(session)
        XCTAssertEqual(session.phase, .stopped)
        await store.updateImage(session)
        XCTAssertTrue(store.imageUpdateTasks.isEmpty)
        let created = await store.create(session.computer, source: nil)
        XCTAssertFalse(created)
    }
}
