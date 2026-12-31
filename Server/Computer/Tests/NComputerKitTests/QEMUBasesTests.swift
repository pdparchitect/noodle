// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation
import XCTest
@testable import NComputerKit

/// Small images only. Never start a machine or touch the server's data.
@MainActor final class QEMUBasesTests: XCTestCase {
    private let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let fm = FileManager.default
    private var windows: QEMUBases { QEMUBases(data: data, system: .windows) }

    override func setUp() async throws {
        _ = try ComputerLibrary(root: data)
    }

    override func tearDown() async throws {
        try? fm.removeItem(at: data)
    }

    private func makeWindows(_ folder: URL) throws {
        let base = WindowsBase(folder: folder)
        for file in [base.disk, base.variables, base.password] { try Data([1]).write(to: file) }
        try base.markCurrent()
    }

    private func requireTools() throws {
        for tool in ["qemu-img", "qemu-io"] where QEMUWindows.program(tool) == nil {
            throw XCTSkip("Needs \(tool) from qemu-utils.")
        }
    }

    private func image(_ folder: URL, pattern: Int) async throws {
        try makeWindows(folder)
        let disk = WindowsBase(folder: folder).disk
        try await QEMUWindows.run("qemu-img", ["create", "-q", "-f", "qcow2", disk.path, "1M"])
        try await QEMUWindows.run("qemu-io", ["-f", "qcow2", "-c", "write -P \(pattern) 0 4096", disk.path])
    }

    private func overlay(_ path: String, on backing: String) async throws -> URL {
        let disk = data.appendingPathComponent(path)
        try fm.createDirectory(at: disk.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await QEMUWindows.run("qemu-img", ["create", "-q", "-f", "qcow2", "-F", "qcow2", "-b", backing, disk.path])
        return disk
    }

    private func verify(_ disk: URL, pattern: Int) async throws {
        try await QEMUWindows.run("qemu-io", ["-r", "-f", "qcow2", "-c", "read -P \(pattern) 0 4096", disk.path])
    }

    func testOutdatedLegacyAndSameVersionRebuildKeepTheirOriginalSectors() async throws {
        try requireTools()
        let legacy = WindowsBase(folder: data.appendingPathComponent("Windows"))
        try fm.createDirectory(at: legacy.folder, withIntermediateDirectories: true)
        try await image(legacy.folder, pattern: 17)
        let original = try Data(contentsOf: legacy.disk)
        let old = try await windows.install { _ in XCTFail("Should reuse the legacy base") } attach: { source in
            XCTAssertEqual(source.path, legacy.folder.path)
            return try await overlay("Computers/first/disk.qcow2", on: "../../Windows/Base.qcow2")
        }
        try JSONEncoder().encode(["version": WindowsBase.version - 1]).write(to: legacy.marker)
        let (second, middle) = try await windows.install { try await image($0, pattern: 34) } attach: { source in
            let base = WindowsBase(folder: source)
            return (base, try await overlay("Computers/second/disk.qcow2", on: base.disk.path))
        }
        XCTAssertNotEqual(legacy.folder.path, second.folder.path)
        try fm.removeItem(at: second.variables)
        let (third, newest) = try await windows.install { try await image($0, pattern: 51) } attach: { source in
            let base = WindowsBase(folder: source)
            return (base, try await overlay("Computers/third/disk.qcow2", on: base.disk.path))
        }
        XCTAssertNotEqual(second.folder.path, third.folder.path)
        XCTAssertEqual(try Data(contentsOf: legacy.disk), original)
        try await verify(old, pattern: 17)
        try await verify(middle, pattern: 34)
        try await verify(newest, pattern: 51)
        try fm.removeItem(at: old)
        await windows.cleanAfterDeletion()
        for file in [legacy.marker, legacy.disk, legacy.variables, legacy.password] { XCTAssertFalse(fm.fileExists(atPath: file.path)) }
        XCTAssertTrue(fm.fileExists(atPath: second.password.path))
        try fm.removeItem(at: middle)
        await windows.cleanAfterDeletion()
        XCTAssertFalse(fm.fileExists(atPath: second.folder.path))
        try await verify(newest, pattern: 51)
    }

    func testIndirectAndUnresolvedChainsInStagingDeferRemoval() async throws {
        try requireTools()
        let base = try await windows.install { try await image($0, pattern: 68) } attach: { WindowsBase(folder: $0) }
        let layer = try await overlay("snapshots/layer.qcow2", on: base.disk.path)
        let top = try await overlay("Staging/pending/disk.qcow2", on: layer.path)
        try fm.removeItem(at: base.marker)
        let next = try await windows.install { try await image($0, pattern: 85) } attach: { WindowsBase(folder: $0) }
        try await verify(top, pattern: 68)
        try fm.removeItem(at: layer)
        await windows.cleanAfterDeletion()
        XCTAssertTrue(fm.fileExists(atPath: base.disk.path))
        try Data("not an image".utf8).write(to: top)
        await windows.cleanAfterDeletion()
        XCTAssertTrue(fm.fileExists(atPath: base.disk.path))
        try fm.removeItem(at: top)
        await windows.cleanAfterDeletion()
        XCTAssertFalse(fm.fileExists(atPath: base.folder.path))
        XCTAssertTrue(next.isCurrent)
    }

    func testFailedInventoryAndUnexpectedFilesNeverAuthorizeRemoval() async throws {
        let old = try await windows.install(make: makeWindows) { WindowsBase(folder: $0) }
        try fm.removeItem(at: old.marker)
        let staging = data.appendingPathComponent("Staging")
        try fm.removeItem(at: staging)
        let next = try await windows.install(make: makeWindows) { WindowsBase(folder: $0) }
        XCTAssertTrue(fm.fileExists(atPath: old.disk.path))
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let missing = data.appendingPathComponent("Computers/missing")
        try fm.createDirectory(at: missing, withIntermediateDirectories: true)
        let computer = Computer(name: "Missing", kind: .windows, installationComplete: true)
        try JSONEncoder().encode(computer).write(to: missing.appendingPathComponent("computer.json"))
        await windows.cleanAfterDeletion()
        XCTAssertTrue(fm.fileExists(atPath: old.disk.path))
        try fm.removeItem(at: missing)
        let extra = old.folder.appendingPathComponent("personal-backup")
        try Data([7]).write(to: extra)
        await windows.cleanAfterDeletion()
        XCTAssertTrue(fm.fileExists(atPath: old.disk.path))
        XCTAssertEqual(try Data(contentsOf: extra), Data([7]))
        try fm.removeItem(at: extra)
        await windows.cleanAfterDeletion()
        XCTAssertFalse(fm.fileExists(atPath: old.folder.path))
        XCTAssertTrue(next.isCurrent)
    }

    func testInterruptedPublicationLeavesThePriorPointerAndCredentialsAlone() async throws {
        let first = try await windows.install(make: makeWindows) { WindowsBase(folder: $0) }
        let pointer = first.folder.deletingLastPathComponent().appendingPathComponent("current")
        try fm.removeItem(at: first.marker)
        do {
            try await windows.install { destination in
                try Data([2]).write(to: WindowsBase(folder: destination).password)
                throw CancellationError()
            } attach: { _ in XCTFail("Incomplete setup") }
            XCTFail("Unexpected publication")
        } catch is CancellationError {}
        XCTAssertEqual(try String(contentsOf: pointer, encoding: .utf8), first.folder.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: first.password), Data([1]))
        try first.markCurrent()
        let reused = try await windows.install { _ in XCTFail("Unexpected rebuild") } attach: { $0 }
        XCTAssertEqual(reused, first.folder)
    }

    func testConcurrentInstallersShareOneCompleteGeneration() async throws {
        var made = 0, attaching = false
        func install() async throws -> URL {
            try await windows.install { destination in
                made += 1
                try await Task.sleep(for: .milliseconds(50))
                try makeWindows(destination)
            } attach: { source in
                XCTAssertFalse(attaching)
                attaching = true
                defer { attaching = false }
                await windows.whenIdle { XCTFail("The installation still holds the base") }
                try await Task.sleep(for: .milliseconds(50))
                return source
            }
        }
        let other = Task { try await install() }
        let first = try await install()
        let second = try await other.value
        XCTAssertEqual(first, second)
        XCTAssertEqual(made, 1)
    }

    func testMacAndLinuxKeepNamedLegacyFirmwareUntilTheLastReferenceGoes() async throws {
        let folder = data.appendingPathComponent("Computers/example")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for system in [QEMUBases.System.macOS, .linux] {
            let store = QEMUBases(data: data, system: system)
            let legacy = system == .linux ? UbuntuBase.current(in: data).folder : MacOSBase.current(in: data).folder
            try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
            let saved = folder.appendingPathComponent("base")
            try legacy.lastPathComponent.write(to: saved, atomically: true, encoding: .utf8)
            let disk = system == .linux ? UbuntuBase(folder: legacy).disk : MacOSBase(folder: legacy).disk
            try Data([9]).write(to: disk)
            let next = try await store.install { destination in
                if system == .linux {
                    let base = UbuntuBase(folder: destination)
                    for file in [base.disk, base.variables] { try Data([2]).write(to: file) }
                    try base.finish(password: "new")
                } else {
                    let base = MacOSBase(folder: destination)
                    for file in [base.disk, base.aux, base.config] { try Data([2]).write(to: file) }
                    try base.finish(identity: .init(ecid: "new", serial: "test"), password: "new")
                }
            } attach: { $0 }
            XCTAssertNotEqual(legacy.path, next.path)
            XCTAssertEqual(try Data(contentsOf: disk), Data([9]))
            try fm.removeItem(at: saved)
            await store.cleanAfterDeletion()
            XCTAssertFalse(fm.fileExists(atPath: legacy.path))
            XCTAssertTrue(fm.fileExists(atPath: next.path))
        }
    }
}
