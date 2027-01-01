// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation
import XCTest
@testable import NComputerKit

/// An Ubuntu computer as QEMU runs it: a thin disk over its base, the agent's virtio port, and the disc Ubuntu's own
/// first-start setup, cloud-init, reads; and the base, made once from Ubuntu's cloud image with the desktop and agent.
final class UbuntuMachineTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/data/Computers/A")
    private let base = UbuntuBase(folder: URL(fileURLWithPath: "/data/Linux/ubuntu-24.04-1"))
    private let firmware = WindowsFirmware(code: URL(fileURLWithPath: "/fw/code.fd"), variables: URL(fileURLWithPath: "/fw/vars.fd"))
    private let id = UUID(uuidString: "6E1F2A30-0000-4000-8000-000000000001")!

    private func machine(_ architecture: WindowsArchitecture = .arm64) -> UbuntuMachine {
        UbuntuMachine(folder: folder, id: id, firmware: firmware, cpus: 4, memoryGiB: 6, architecture: architecture)
    }

    func testAComputerRunsOnItsOwnDiskAndReachesNcomputerdThroughTheAgentsPort() {
        let arguments = machine().arguments(seed: folder.appendingPathComponent("seed.iso"), virtioGPU: true)
        let line = arguments.joined(separator: " ")
        XCTAssertTrue(line.contains("-accel kvm"), line)
        XCTAssertTrue(line.contains("-smp 4 -m 6G"), line)
        XCTAssertTrue(line.contains("if=pflash,format=raw,readonly=on,file=/fw/code.fd"), line)
        XCTAssertTrue(line.contains("if=pflash,format=raw,file=/data/Computers/A/efivars.fd"), line)
        XCTAssertTrue(line.contains("file=/data/Computers/A/disk.qcow2,format=qcow2"), line)
        XCTAssertTrue(line.contains("socket,id=agent,path=/data/Computers/A/run/agent.sock,server=on,wait=off"), line)
        XCTAssertTrue(line.contains("virtserialport,bus=serial0.0,chardev=agent,name=org.noodle.agent"), line)
        XCTAssertTrue(line.contains("file=/data/Computers/A/seed.iso,format=raw,readonly=on"), line)
        XCTAssertTrue(line.contains("virtio-gpu-pci"), line)
        XCTAssertTrue(line.contains("-qmp unix:/data/Computers/A/run/qmp.sock,server=on,wait=off"), line)
        XCTAssertTrue(line.contains("-pidfile /data/Computers/A/run/qemu.pid"), line)
        XCTAssertEqual(arguments.last, "-daemonize")
        XCTAssertTrue(line.contains("virt,gic-version=3"), line)
        XCTAssertTrue(machine(.x64).arguments(seed: nil, virtioGPU: true).joined(separator: " ").contains("-machine q35"))
        XCTAssertFalse(machine().arguments(seed: nil, virtioGPU: true).joined(separator: " ").contains("seed"))
    }

    /// A QEMU without virtio's GPU, as Noodle Server Computer's own and some systems' are, shows Ubuntu on the
    /// firmware's framebuffer on Arm, as Windows', and on a PC's standard VGA.
    func testWithoutVirtiosGPUUbuntuShowsOnTheFramebuffer() {
        let arm = machine().arguments(seed: nil, virtioGPU: false)
        XCTAssertTrue(arm.contains("ramfb"), "\(arm)")
        XCTAssertFalse(arm.joined(separator: " ").contains("virtio-gpu"))
        let pc = machine(.x64).arguments(seed: nil, virtioGPU: false)
        XCTAssertTrue(pc.contains("VGA,xres=1920,yres=1080"), "\(pc)")
    }

    func testEachComputersDiskIsThinOverTheBasesWhichOnlyIsRead() {
        XCTAssertEqual(machine().thinDisk(on: base.disk, gibibytes: 64),
                       ["create", "-q", "-f", "qcow2", "-b", "/data/Linux/ubuntu-24.04-1/disk.qcow2", "-F", "qcow2", "/data/Computers/A/disk.qcow2", "64G"])
    }

    /// Each computer names itself after its own name, has an identity of its own, and makes no account besides the
    /// base's: cloud-init otherwise makes its default one.
    func testAComputerNamesItselfAndMakesNoOtherAccount() {
        let meta = UbuntuSetup.metaData(instance: id.uuidString.lowercased(), hostname: UbuntuSetup.hostname(for: "Builder 2"))
        XCTAssertTrue(meta.contains("instance-id: 6e1f2a30-0000-4000-8000-000000000001"), meta)
        XCTAssertTrue(meta.contains("local-hostname: builder-2"), meta)
        XCTAssertTrue(UbuntuSetup.computerUserData.hasPrefix("#cloud-config\n"))
        XCTAssertTrue(UbuntuSetup.computerUserData.contains("users: []"))
        XCTAssertTrue(UbuntuSetup.computerUserData.contains("manage_etc_hosts: localhost"))
    }

    func testHostNamesAreWhatLinuxTakes() {
        XCTAssertEqual(UbuntuSetup.hostname(for: "Builder 2"), "builder-2")
        XCTAssertEqual(UbuntuSetup.hostname(for: "  Fred's  box!! "), "fred-s-box")
        XCTAssertEqual(UbuntuSetup.hostname(for: "Ünï"), "n")
        XCTAssertEqual(UbuntuSetup.hostname(for: "🙂"), "ubuntu")
        XCTAssertEqual(UbuntuSetup.hostname(for: String(repeating: "a", count: 80)).count, 63)
    }

    /// The base installs the desktop and the account bots use, runs the agent's setup from the same disc, and
    /// restarts into the desktop, where the agent says hello.
    func testTheBaseInstallsTheDesktopAndTheAgent() {
        let data = UbuntuSetup.baseUserData(password: "Nd-secret")
        XCTAssertTrue(data.hasPrefix("#cloud-config\n"))
        XCTAssertTrue(data.contains("- name: agent"), data)
        XCTAssertTrue(data.contains(#"password: "Nd-secret""#), data)
        XCTAssertTrue(data.contains("ubuntu-desktop-minimal"), data)
        XCTAssertTrue(data.contains("wl-clipboard, xclip"))
        XCTAssertTrue(data.contains("/setup.sh"), data)
        XCTAssertTrue(data.contains("mode: reboot"), data)
    }

    /// A setup that fails, as when Ubuntu's archive cannot be reached, turns the base off, so ncomputerd hears at once
    /// rather than wait the hour and a half a desktop may take to install. Only one that worked restarts it: cloud-init
    /// restarting it regardless would win over turning it off, and the restarted base never sets up again.
    func testAFailedSetupTurnsTheBaseOff() {
        let data = UbuntuSetup.baseUserData(password: "Nd-secret")
        XCTAssertTrue(data.contains("sh /run/noodle/setup.sh && touch /run/noodle-ready || poweroff"), data)
        XCTAssertTrue(data.contains("condition: test -f /run/noodle-ready"), data)
        XCTAssertFalse(data.contains("condition: true"), data)
    }

    /// Only the base's console is kept, for whoever looks into a setup that failed: a computer's could grow to fill the
    /// server's disk, outside its own.
    func testOnlyTheBaseKeepsItsConsole() {
        let computer = machine().arguments(seed: nil, virtioGPU: true).joined(separator: " ")
        XCTAssertTrue(computer.contains("-serial none"), computer)
        var making = machine()
        making.keepsConsole = true
        XCTAssertTrue(making.arguments(seed: nil, virtioGPU: true).joined(separator: " ").contains("-serial file:/data/Computers/A/run/console.log"))
    }

    /// A computer whose network is off has no network card at all, so that QEMU adds none of its own; the agent's port
    /// is not on the network and stays.
    func testWithItsNetworkOffUbuntuHasNoNetworkCard() {
        var offline = machine()
        offline.network = false
        let line = offline.arguments(seed: nil, virtioGPU: true).joined(separator: " ")
        XCTAssertTrue(line.contains("-nic none"), line)
        XCTAssertFalse(line.contains("virtio-net"), line)
        XCTAssertTrue(line.contains("name=org.noodle.agent"))
        XCTAssertTrue(machine().arguments(seed: nil, virtioGPU: true).joined(separator: " ").contains("-nic user,model=virtio-net-pci"))
    }

    /// Making the base needs room for the image, the desktop and the base itself, and says so before it starts.
    func testMakingTheBaseNeedsRoom() throws {
        XCTAssertNoThrow(try UbuntuBase.checkRoom(available: Int64(UbuntuBase.roomGiB) << 30))
        XCTAssertThrowsError(try UbuntuBase.checkRoom(available: 5 << 30)) { error in
            XCTAssertEqual(error.localizedDescription,
                           "Setting up Ubuntu needs \(UbuntuBase.roomGiB) GB free where Noodle Computer keeps its computers, and there are 5 GB.")
        }
    }

    func testABaseIsTheReleasesAndCurrentOnlyOnceFinished() throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("ubuntu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: data) }
        let base = UbuntuBase.current(in: data)
        XCTAssertEqual(base.folder.path, data.appendingPathComponent("Linux/ubuntu-24.04-\(UbuntuBase.version)").path)
        try FileManager.default.createDirectory(at: base.folder, withIntermediateDirectories: true)
        for file in [base.disk, base.variables] { FileManager.default.createFile(atPath: file.path, contents: Data()) }
        XCTAssertFalse(base.isCurrent)
        try base.finish(password: "Nd-secret")
        XCTAssertTrue(base.isCurrent)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: base.disk.path))[.posixPermissions] as? Int, 0o444)
        XCTAssertEqual(try String(contentsOf: base.password, encoding: .utf8), "Nd-secret")
    }

    func testTheCloudImageIsCheckedAgainstUbuntusSums() {
        let sums = """
        1111111111111111111111111111111111111111111111111111111111111111 *ubuntu-24.04-server-cloudimg-amd64.img
        2222222222222222222222222222222222222222222222222222222222222222 *ubuntu-24.04-server-cloudimg-arm64.img
        """
        XCTAssertEqual(UbuntuRelease.image(for: .arm64), "ubuntu-24.04-server-cloudimg-arm64.img")
        XCTAssertEqual(UbuntuRelease.sum(of: UbuntuRelease.image(for: .arm64), in: sums), String(repeating: "2", count: 64))
        XCTAssertNil(UbuntuRelease.sum(of: "other.img", in: sums))
    }
}
