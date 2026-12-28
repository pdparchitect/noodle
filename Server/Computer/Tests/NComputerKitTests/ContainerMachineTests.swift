// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NComputerKit

/// What ncomputerd needs on this machine to run Linux computers, and what it gives them.
final class ContainerMachineTests: XCTestCase {
    /// A computer cannot reach a resolver on this machine's loopback, as systemd-resolved's stub; it is given the
    /// servers behind it.
    func testComputersAreGivenTheResolversTheyCanReach() {
        let stub = "nameserver 127.0.0.53\noptions edns0 trust-ad\nsearch example.ts.net\n"
        let upstream = "# This is /run/systemd/resolve/resolv.conf\nnameserver 192.168.1.1\nnameserver fe80::1%wlan0\nnameserver 1.1.1.1\n"
        XCTAssertEqual(ContainerNetwork.nameservers(from: [stub, upstream]), ["192.168.1.1", "1.1.1.1"])
        XCTAssertEqual(ContainerNetwork.nameservers(from: ["nameserver 10.0.0.2\n", upstream]), ["10.0.0.2"], "The first file with any")
        XCTAssertEqual(ContainerNetwork.nameservers(from: [stub]), [])
    }

    /// The kernel computers boot is the Mac's own, pinned by its checksum: found beside ncomputerd once installed, in
    /// its data folder, or in the checkout it was built from once Git LFS fetched it.
    func testTheKernelIsTheMacsPinnedOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let checkout = root.appendingPathComponent("noodle")
        let runtime = checkout.appendingPathComponent("Computer/Resources/Runtime")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        let program = checkout.appendingPathComponent(".build/linux-computer-linux/debug/ncomputerd")
        let data = root.appendingPathComponent("data")

        // Git LFS's pointer is not a kernel.
        try Data("version https://git-lfs.github.com/spec/v1\n".utf8).write(to: runtime.appendingPathComponent("vmlinux-arm64"))
        XCTAssertNil(ContainerTools.kernel(beside: program, data: data, checksum: ContainerTools.pinnedKernel))
        let kernel = Data(repeating: 7, count: 2_000_000)
        try kernel.write(to: runtime.appendingPathComponent("vmlinux-arm64"))
        XCTAssertNil(ContainerTools.kernel(beside: program, data: data, checksum: "0000"), "Another kernel is refused")
        let pinned = ContainerTools.sha256Hex(of: runtime.appendingPathComponent("vmlinux-arm64"))
        XCTAssertEqual(ContainerTools.kernel(beside: program, data: data, checksum: pinned ?? "")?.standardizedFileURL.path,
                       runtime.appendingPathComponent("vmlinux-arm64").standardizedFileURL.path)
        XCTAssertEqual(ContainerTools.pinnedKernel, "08c33f0a0580e92a7ed08e4d40d593a7dd4ca738ee5906b06f329d973d37e616", "The Mac's")

        let own = data.appendingPathComponent("Runtime")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try kernel.write(to: own.appendingPathComponent("vmlinux-arm64"))
        XCTAssertEqual(ContainerTools.kernel(beside: root.appendingPathComponent("bin/ncomputerd"), data: data, checksum: pinned ?? "")?.path,
                       own.appendingPathComponent("vmlinux-arm64").path)
    }

    /// Cloud Hypervisor comes from runtime/ beside ncomputerd when Noodle Server Computer brings it, before one beside
    /// ncomputerd or installed.
    func testCloudHypervisorComesFromTheRuntimeNcomputerdBrings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("ncomputerd"), bin = folder.appendingPathComponent("runtime/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for hypervisor in [folder.appendingPathComponent("cloud-hypervisor"), bin.appendingPathComponent("cloud-hypervisor")] {
            try Data("#!/bin/sh\n".utf8).write(to: hypervisor)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hypervisor.path)
        }
        let program = folder.appendingPathComponent("ncomputerd")
        XCTAssertEqual(ContainerTools.runtime(beside: program), folder.appendingPathComponent("runtime"))
        XCTAssertEqual(ContainerTools.hypervisor(beside: program, data: root.appendingPathComponent("data")),
                       bin.appendingPathComponent("cloud-hypervisor"))
    }

    /// Each running computer has its own address on the computers' bridge, behind the bridge's own, and its own TAP
    /// device, named so ncomputerd knows its own after a restart.
    func testEachRunningComputerHasItsOwnAddressAndTAP() throws {
        var leases = ContainerNetwork.Leases()
        let first = try leases.take("a"), second = try leases.take("b")
        XCTAssertEqual(first.description, "10.213.64.2/24")
        XCTAssertEqual(second.description, "10.213.64.3/24")
        leases.release("a")
        XCTAssertEqual(try leases.take("c").description, "10.213.64.2/24", "A stopped computer's address is free again")
        XCTAssertEqual(ContainerNetwork.gateway.description, "10.213.64.1")
        for id in 0..<251 { _ = try? leases.take("more-\(id)") }  // .2 to .254, with b and c holding two
        XCTAssertThrowsError(try leases.take("one too many"))

        let name = ContainerNetwork.tapName(for: "6F0D3B8C-1111-2222-3333-444455556666")
        XCTAssertEqual(name, "nct6f0d3b8c111")
        XCTAssertLessThan(name.utf8.count, 16, "Linux names interfaces in 15 bytes")
        XCTAssertTrue(ContainerNetwork.isOwnTAP(name))
        XCTAssertFalse(ContainerNetwork.isOwnTAP("czt0123456789"))
    }

    /// There is no GPU under Cloud Hypervisor: a Desktop's X server draws into memory, through the image's own hook
    /// for its server's configuration, and people and bots see and use it through its surface, as on the Mac.
    func testADesktopDrawsIntoMemoryWithoutAGPU() {
        let configuration = ContainerDesktop.xorgConfiguration
        XCTAssertTrue(configuration.contains(#"Driver "dummy""#))
        XCTAssertTrue(configuration.contains(#"Option "AutoAddDevices" "false""#), "No udev and no input devices: input comes through the surface")
        XCTAssertTrue(configuration.contains(#"Modes "1920x1080""#))
        XCTAssertFalse(configuration.contains("InputDevice \""), "No device to wait for")
        XCTAssertEqual(ContainerDesktop.configurationPath, "/etc/desktop/xorg.conf")
    }

    /// A stopped computer's writable disk grows on this machine: the image gets larger and its ext4 file system fills it,
    /// whole and clean, with what was on it kept.
    func testAWritableDiskGrowsWithItsFileSystem() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/mkfs.ext4") || FileManager.default.isExecutableFile(atPath: "/sbin/mkfs.ext4") else {
            throw XCTSkip("e2fsprogs is not installed here.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = folder.appendingPathComponent("Upper.ext4")
        FileManager.default.createFile(atPath: disk.path, contents: nil)
        try FileHandle(forWritingTo: disk).truncate(atOffset: 32 << 20)
        let make = Process()
        make.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        make.arguments = ["mkfs.ext4", "-q", "-F", "-L", "kept", disk.path]
        try make.run(); make.waitUntilExit()
        XCTAssertEqual(make.terminationStatus, 0)

        try ContainerDisks.grow(disk, to: 64 << 20)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: disk.path)[.size] as? Int, 64 << 20)
        let pipe = Pipe(), look = Process()
        look.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        look.arguments = ["dumpe2fs", "-h", disk.path]
        look.standardOutput = pipe; look.standardError = Pipe()
        try look.run(); look.waitUntilExit()
        let header = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        func field(_ name: String) -> Int? {
            header.split(separator: "\n").first { $0.hasPrefix(name + ":") }.flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) }
        }
        let blocks = try XCTUnwrap(field("Block count")), size = try XCTUnwrap(field("Block size"))
        XCTAssertEqual(blocks * size, 64 << 20, "The file system fills the disk")
        XCTAssertTrue(header.contains("Filesystem volume name:   kept"), "The same file system, grown")
        XCTAssertThrowsError(try ContainerDisks.grow(disk, to: 16 << 20), "Never shrinks")
    }
}
