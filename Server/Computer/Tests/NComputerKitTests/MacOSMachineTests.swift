// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NComputerKit

/// How ncomputerd runs a macOS computer under reims' QEMU: its own thin disk over the base, the base's identity, and
/// a second network card that reaches nothing but ncomputerd's agent socket.
final class MacOSMachineTests: XCTestCase {
    private let base = MacOSBase(folder: URL(fileURLWithPath: "/data/macOS/26C91-1"))
    private let identity = MacOSBase.Identity(ecid: "0xec1b2b9a970ce99f", serial: "REIMSF8QMVEPCKE")
    private let id = UUID(uuidString: "9CA96BC2-7F82-4D11-8E2A-0123456789AB")!

    private func machine() -> MacOSMachine {
        MacOSMachine(folder: URL(fileURLWithPath: "/data/Computers/\(id.uuidString)"), id: id, base: base, identity: identity,
                     cpus: 4, memoryGiB: 6)
    }

    private func value(after flag: String, containing part: String, in arguments: [String]) -> String? {
        zip(arguments, arguments.dropFirst()).first { $0.0 == flag && (part.isEmpty || $0.1.contains(part)) }?.1
    }

    func testAComputerRunsOnItsOwnDiskWithTheBasesIdentity() {
        let arguments = machine().arguments(firmware: URL(fileURLWithPath: "/rt/macos/share/ambrosia/ambrosia-0.1.5.bin"))
        let folder = "/data/Computers/\(id.uuidString)"
        XCTAssertEqual(value(after: "-machine", containing: "vmapple", in: arguments),
                       "vmapple,uuid=0xec1b2b9a970ce99f,memory-backend=ram,dump-guest-core=off")
        XCTAssertEqual(value(after: "-global", containing: "serial", in: arguments), "vmapple-cfg.serial=REIMSF8QMVEPCKE")
        XCTAssertEqual(value(after: "-m", containing: "M", in: arguments), "6144M")
        XCTAssertEqual(value(after: "-object", containing: "memfd", in: arguments),
                       "memory-backend-memfd,id=ram,size=6144M,share=on,prealloc=on")
        XCTAssertEqual(value(after: "-smp", containing: "", in: arguments), "4")
        XCTAssertEqual(value(after: "-bios", containing: "", in: arguments), "/rt/macos/share/ambrosia/ambrosia-0.1.5.bin")
        // The firmware reads both disks as flash, and macOS as virtio disks; QEMU may open the thin disk twice only
        // while the flash's view of it only reads.
        let drives = zip(arguments, arguments.dropFirst()).filter { $0.0 == "-drive" }.map(\.1)
        XCTAssertEqual(drives, [
            "file=\(folder)/aux.img,if=pflash,format=raw",
            "file=\(folder)/disk.qcow2,if=pflash,format=qcow2,readonly=on,file.locking=off",
            "file=\(folder)/aux.img,if=none,id=aux,format=raw",
            "file=\(folder)/disk.qcow2,if=none,id=root,format=qcow2",
        ])
        XCTAssertTrue(arguments.contains("vmapple-virtio-blk-pci,variant=aux,drive=aux"))
        XCTAssertTrue(arguments.contains("vmapple-virtio-blk-pci,variant=root,drive=root"))
        XCTAssertTrue(arguments.contains("reims-graphics-pci,id=gfx"))
        XCTAssertEqual(value(after: "-device", containing: "loader", in: arguments),
                       "loader,file=/data/macOS/26C91-1/config.cpio,addr=0x120000000,force-raw=on")
        XCTAssertEqual(value(after: "-qmp", containing: "", in: arguments), "unix:\(folder)/run/qmp.sock,server=on,wait=off")
        XCTAssertEqual(value(after: "-pidfile", containing: "", in: arguments), "\(folder)/run/qemu.pid")
        XCTAssertTrue(arguments.contains("-daemonize"))
        XCTAssertEqual(value(after: "-display", containing: "", in: arguments), "none")
    }

    /// The agent's card reaches only the agent's socket, and each computer's cards have addresses of their own.
    func testTheAgentsCardReachesOnlyNcomputerd() {
        let arguments = machine().arguments(firmware: URL(fileURLWithPath: "/a.bin"))
        let folder = "/data/Computers/\(id.uuidString)"
        XCTAssertEqual(value(after: "-netdev", containing: "id=net0", in: arguments), "user,id=net0,ipv6=off")
        XCTAssertEqual(value(after: "-netdev", containing: "id=agent", in: arguments),
                       "user,id=agent,ipv6=off,restrict=on,net=10.0.3.0/24,guestfwd=tcp:10.0.3.100:7000-unix:\(folder)/run/agent.sock,,server=on,,wait=off")
        XCTAssertEqual(value(after: "-device", containing: "netdev=net0", in: arguments), "virtio-net-pci,netdev=net0,mac=52:54:00:9c:a9:6b,romfile=")
        XCTAssertEqual(value(after: "-device", containing: "netdev=agent", in: arguments), "virtio-net-pci,netdev=agent,mac=52:54:00:c2:7f:82,romfile=")
        let other = MacOSMachine(folder: URL(fileURLWithPath: "/x"), id: UUID(), base: base, identity: identity, cpus: 2, memoryGiB: 4)
        XCTAssertNotEqual(other.addresses.network, machine().addresses.network)
    }

    /// A computer whose network is off has only the agent's card, which reaches nothing but ncomputerd, as on the Mac.
    func testWithItsNetworkOffMacOSHasOnlyTheAgentsCard() {
        var offline = machine()
        offline.network = false
        let arguments = offline.arguments(firmware: URL(fileURLWithPath: "/a.bin"))
        XCTAssertNil(value(after: "-netdev", containing: "id=net0", in: arguments))
        XCTAssertNil(value(after: "-device", containing: "netdev=net0", in: arguments))
        XCTAssertNotNil(value(after: "-netdev", containing: "id=agent", in: arguments))
        XCTAssertNotNil(value(after: "-device", containing: "netdev=agent", in: arguments))
    }

    func testEachComputersDiskIsThinOverTheBasesWhichOnlyIsRead() {
        XCTAssertEqual(machine().thinDisk, ["create", "-q", "-f", "qcow2", "-b", "/data/macOS/26C91-1/disk.img", "-F", "raw",
                                            "/data/Computers/\(id.uuidString)/disk.qcow2"])
    }

    /// The base's first start, under reims-ctl, has the agent's card and the setup files on it as well.
    func testTheBasesFirstStartCarriesTheAgentsCardAndTheSetupFiles() {
        let making = URL(fileURLWithPath: "/data/macOS/making")
        XCTAssertEqual(MacOSBase.firstStartArguments(in: making), [
            "-netdev", "user,id=agent,ipv6=off,restrict=on,net=10.0.3.0/24,guestfwd=tcp:10.0.3.100:7000-unix:/data/macOS/making/agent.sock,,server=on,,wait=off,guestfwd=tcp:10.0.3.101:80-cmd:cat /data/macOS/making/setup.tar",
            "-device", "virtio-net-pci,netdev=agent,mac=52:54:00:4e:00:01,romfile=",
        ])
        XCTAssertEqual(MacOSBase.setupCommand,
                       "mkdir -p /tmp/noodle && nc -w 5 10.0.3.101 80 | tar -x -C /tmp/noodle && sudo zsh /tmp/noodle/setup.sh")
    }

    /// Each release's base has a folder of its own, kept as long as computers are thin disks over it.
    func testABaseIsTheReleasesAndCurrentOnlyOnceFinished() throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: data) }
        let base = MacOSBase.current(in: data)
        XCTAssertEqual(base.folder.lastPathComponent, "\(MacOSRelease.build)-\(MacOSBase.version)")
        XCTAssertFalse(base.isCurrent)
        try FileManager.default.createDirectory(at: base.folder, withIntermediateDirectories: true)
        for file in [base.disk, base.aux, base.config] { FileManager.default.createFile(atPath: file.path, contents: Data([1])) }
        XCTAssertFalse(base.isCurrent, "Not until its identity is kept")
        try base.finish(identity: identity, password: "pw")
        XCTAssertTrue(base.isCurrent)
        XCTAssertEqual(base.identity, identity)
        XCTAssertEqual(try String(contentsOf: base.password, encoding: .utf8), "pw")
    }

    /// What reims-ctl says of the machine it made: its identity in vm.toml, its settled bundle in the command it prints.
    func testTheBasesIdentityAndBundleAreReadFromReimsCtl() {
        let record = """
        name = "base"
        disk = "disk.img"

        [vmapple]
        aux = "aux.img"
        ecid = "0xec1b2b9a970ce99f"
        serial = "REIMSF8QMVEPCKE"
        """
        XCTAssertEqual(MacOSBase.Identity(record: record), identity)
        XCTAssertNil(MacOSBase.Identity(record: "name = \"base\""))
        let command = """
          -device 'reims-graphics-pci,id=gfx' \\
          -device 'loader,file=/r/data/reims-ctl/prebuilt/Config-543fe8ed50d22707.cpio,addr=0x120000000,force-raw=on' \\
        """
        XCTAssertEqual(MacOSBase.bundle(in: command)?.path, "/r/data/reims-ctl/prebuilt/Config-543fe8ed50d22707.cpio")
    }

    /// A base ncomputerd was making when it stopped is turned off once it picks up the installation again, rather than
    /// left running with nobody going through its setup, holding memory and one of the two Macs Apple's licence allows.
    @MainActor func testABaseLeftMakingIsTurnedOffWhenAnInstallationIsPickedUpAgain() async throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: data) }
        let machine = data.appendingPathComponent("macOS/reims/data/reims-ctl/vms/base")
        try FileManager.default.createDirectory(at: machine, withIntermediateDirectories: true)
        let left = Process()
        left.executableURL = URL(fileURLWithPath: "/bin/bash")
        // Block in bash itself so stopping the stand-in never leaves a child process behind.
        let pidFile = machine.appendingPathComponent("qemu.pid")
        left.standardInput = Pipe()
        left.arguments = ["-c", #"exec -a qemu-system-aarch64 /bin/bash -c 'read -r -t 10 line' -pidfile "$1""#,
                          "fixture", pidFile.path]
        try left.run()
        defer {
            if left.isRunning { left.terminate() }
            left.waitUntilExit()
        }
        try "\(left.processIdentifier)".write(to: pidFile, atomically: true, encoding: .utf8)
        // Wait for exec to install the exact command line the service looks for.
        for _ in 0..<500 {
            if !left.isRunning || QEMUWindows.running(pidFile) == left.processIdentifier { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(QEMUWindows.running(pidFile), left.processIdentifier)

        let host = QEMUMacOS(data: data, guest: nil, runtime: data)
        do {
            _ = try await host.awaitInstallation(in: data.appendingPathComponent("Computers/one"))
            XCTFail("Reached an agent in a computer that never ran")
        } catch {}
        left.waitUntilExit()
        XCTAssertEqual(left.terminationReason, .uncaughtSignal)
        XCTAssertEqual(left.terminationStatus, SIGKILL)
    }

    /// Apple's licence lets a Mac run two macOS virtual machines besides its own: the running ones are counted.
    func testRunningMacsAreCounted() throws {
        let proc = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: proc) }
        for (pid, line) in [("10", "qemu-system-aarch64\0-machine\0vmapple,uuid=1\0"), ("11", "qemu-system-aarch64\0-machine\0virt\0"),
                            ("12", "/rt/bin/qemu-system-aarch64\0-machine\0vmapple,uuid=2\0"), ("self", "x")] {
            try FileManager.default.createDirectory(at: proc.appendingPathComponent(pid), withIntermediateDirectories: true)
            try Data(line.utf8).write(to: proc.appendingPathComponent("\(pid)/cmdline"))
        }
        XCTAssertEqual(QEMUMacOS.runningMacs(proc: proc), 2)
    }
}
