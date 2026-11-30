import Foundation
import XCTest
@testable import NComputerKit

/// How ncomputerd runs Windows 11 for Arm under QEMU and KVM, as the windev script proved it on an Asahi Mac.
final class WindowsMachineTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/srv/c/1")
    private let firmware = WindowsFirmware(code: URL(fileURLWithPath: "/fw/QEMU_EFI.fd"), variables: URL(fileURLWithPath: "/fw/QEMU_VARS.fd"))

    func testItBootsFromItsOwnDiskWithATPMAndOnlySSHForwardedToThisMachine() {
        let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 6, memoryGiB: 8, sshPort: 40022)
        let arguments = machine.arguments()
        let line = arguments.joined(separator: " ")
        XCTAssertEqual(arguments.first, "-name")
        XCTAssertTrue(line.contains("-machine virt,gic-version=3,highmem=on -accel kvm -cpu host,pmu=on"))
        XCTAssertTrue(line.contains("-smp 6 -m 8G"))
        XCTAssertTrue(line.contains("-drive if=pflash,format=raw,readonly=on,file=/fw/QEMU_EFI.fd"))
        XCTAssertTrue(line.contains("-drive if=pflash,format=raw,file=/srv/c/1/efivars.fd"), "Its own copy of the variables")
        XCTAssertTrue(line.contains("file=/srv/c/1/disk.qcow2,format=qcow2"))
        XCTAssertTrue(line.contains("-chardev socket,id=chrtpm,path=/srv/c/1/run/tpm.sock"))
        XCTAssertTrue(line.contains("hostfwd=tcp:127.0.0.1:40022-:22"))
        XCTAssertFalse(line.contains("3389"), "Remote Desktop is not opened to the network")
        XCTAssertTrue(line.contains("-qmp unix:/srv/c/1/run/qmp.sock,server=on,wait=off"))
        XCTAssertTrue(line.contains("-pidfile /srv/c/1/run/qemu.pid"))
        XCTAssertTrue(line.contains("-display none"))
        XCTAssertTrue(line.contains("-daemonize"), "It outlives a restart of ncomputerd")
    }

    func testInstallingAttachesTheWindowsDriversAndAnswersDiscs() {
        let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 4, memoryGiB: 8, sshPort: 40022)
        let line = machine.arguments(installing: .init(windows: URL(fileURLWithPath: "/d/win.iso"), drivers: URL(fileURLWithPath: "/d/virtio.iso"),
                                                       answers: URL(fileURLWithPath: "/srv/c/1/run/answers.iso"))).joined(separator: " ")
        XCTAssertTrue(line.contains("file=/d/win.iso -device usb-storage,drive=winiso,bootindex=1"))
        XCTAssertTrue(line.contains("file=/d/virtio.iso -device usb-storage,drive=virtio"))
        XCTAssertTrue(line.contains("file=/srv/c/1/run/answers.iso -device usb-storage,drive=answers"))
        XCTAssertFalse(machine.arguments().joined(separator: " ").contains("usb-storage"))
    }

    /// Windows calibrates its cycle counter once and crashes if a processor moves between an M1's performance and
    /// efficiency cores, so it is kept to the fastest ones; a machine whose cores are all alike is left alone.
    func testItKeepsToThePerformanceCoresWhereTheyDiffer() {
        XCTAssertEqual(PerformanceCores.fastest(maximumFrequencies: [0: 2064000, 1: 2064000, 2: 3228000, 3: 3228000, 4: 3228000]), [2, 3, 4])
        XCTAssertNil(PerformanceCores.fastest(maximumFrequencies: [0: 3000000, 1: 3000000]))
        XCTAssertNil(PerformanceCores.fastest(maximumFrequencies: [:]))
    }

    func testFirmwareIsFoundWhereItIsInstalledOrInNcomputerdsOwnFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let system = root.appendingPathComponent("edk2")
        XCTAssertNil(WindowsFirmware.find(data: data, installed: [(system.appendingPathComponent("QEMU_EFI.fd"), system.appendingPathComponent("QEMU_VARS.fd"))]))

        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        for name in ["QEMU_EFI.fd", "QEMU_VARS.fd"] { try Data([1]).write(to: system.appendingPathComponent(name)) }
        XCTAssertEqual(WindowsFirmware.find(data: data, installed: [(system.appendingPathComponent("QEMU_EFI.fd"), system.appendingPathComponent("QEMU_VARS.fd"))])?.code,
                       system.appendingPathComponent("QEMU_EFI.fd"))

        let own = data.appendingPathComponent("Firmware")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        for name in ["QEMU_EFI.fd", "QEMU_VARS.fd"] { try Data([2]).write(to: own.appendingPathComponent(name)) }
        XCTAssertEqual(WindowsFirmware.find(data: data, installed: [])?.variables, own.appendingPathComponent("QEMU_VARS.fd"),
                       "Its own folder, for a machine whose packages have none")
    }

    func testTheAnswersMakeAnAccountWithThePasswordAndLetInTheKey() {
        let answers = WindowsSetup.answerFile(computerName: "Build box!", password: "Wd-secret")
        XCTAssertTrue(answers.contains("<Name>agent</Name>"))
        XCTAssertTrue(answers.contains("<Value>Wd-secret</Value>"))
        XCTAssertFalse(answers.contains("@PASSWORD@"))
        XCTAssertTrue(answers.contains("<ComputerName>BUILDBOX</ComputerName>"), "Windows takes up to 15 letters and digits")
        XCTAssertTrue(answers.contains(#"processorArchitecture="arm64""#))
        XCTAssertTrue(WindowsSetup.firstLogon.contains("administrators_authorized_keys"))
        XCTAssertTrue(WindowsSetup.firstLogon.contains("noodle-ready"))
        XCTAssertEqual(WindowsSetup.computerName("a"), "A")
        XCTAssertEqual(WindowsSetup.computerName("!!!"), "WINDOWS")
    }
}
