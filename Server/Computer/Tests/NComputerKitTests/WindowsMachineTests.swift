// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import ComputerBridge
import Foundation
import XCTest
@testable import NComputerKit

/// How ncomputerd runs Windows 11 for Arm under QEMU and KVM, as the windev script proved it on an Asahi Mac.
final class WindowsMachineTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/srv/c/1")
    private let firmware = WindowsFirmware(code: URL(fileURLWithPath: "/fw/QEMU_EFI.fd"), variables: URL(fileURLWithPath: "/fw/QEMU_VARS.fd"))

    func testNetworkRuntimeMatchesThePackagedProgram() async throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let record = fixture.appendingPathExtension("noodle-v2.sha256")
        defer {
            try? FileManager.default.removeItem(at: fixture)
            try? FileManager.default.removeItem(at: record)
        }
        try Data("runtime".utf8).write(to: fixture)
        do { try await QEMUWindows.checkNetworkRuntime(fixture.path); XCTFail("Used an earlier runtime") }
        catch { XCTAssertTrue(error.localizedDescription.contains("matching")) }
        try XCTUnwrap(ContainerTools.sha256Hex(of: fixture)).write(to: record, atomically: true, encoding: .utf8)
        try await QEMUWindows.checkNetworkRuntime(fixture.path)
        try Data("other".utf8).write(to: fixture)
        do { try await QEMUWindows.checkNetworkRuntime(fixture.path); XCTFail("Used a different runtime") }
        catch { XCTAssertTrue(error.localizedDescription.contains("matching")) }
    }

    /// Noodle Computer's agent talks over the virtio-serial port org.noodle.agent, as on the Mac; nothing in Windows
    /// listens on the network for it.
    func testItBootsFromItsOwnDiskWithATPMAndTheAgentsPort() {
        let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 6, memoryGiB: 8, architecture: .arm64)
        let arguments = machine.arguments()
        let line = arguments.joined(separator: " ")
        XCTAssertEqual(arguments.first, "-name")
        XCTAssertTrue(line.contains("-machine virt,gic-version=3,highmem=on -accel kvm -cpu host,pmu=on"))
        XCTAssertTrue(line.contains("-smp 6 -m 8G"))
        XCTAssertTrue(line.contains("-drive if=pflash,format=raw,readonly=on,file=/fw/QEMU_EFI.fd"))
        XCTAssertTrue(line.contains("-drive if=pflash,format=raw,file=/srv/c/1/efivars.fd"), "Its own copy of the variables")
        XCTAssertTrue(line.contains("file=/srv/c/1/disk.qcow2,format=qcow2"))
        XCTAssertTrue(line.contains("-chardev socket,id=chrtpm,path=/srv/c/1/run/tpm.sock"))
        XCTAssertTrue(line.contains("-device virtio-serial-pci,id=serial0"))
        XCTAssertTrue(line.contains("-chardev socket,id=agent,path=/srv/c/1/run/agent.sock,server=on,wait=off"))
        XCTAssertTrue(line.contains("-device virtserialport,bus=serial0.0,chardev=agent,name=org.noodle.agent"))
        XCTAssertTrue(line.contains("-nic user,model=virtio-net-pci"))
        XCTAssertFalse(line.contains("hostfwd"), "Nothing in Windows is reached over the network")
        XCTAssertTrue(line.contains("-qmp unix:/srv/c/1/run/qmp.sock,server=on,wait=off"))
        XCTAssertTrue(line.contains("-pidfile /srv/c/1/run/qemu.pid"))
        XCTAssertTrue(line.contains("-display none"))
        XCTAssertTrue(line.contains("-daemonize"), "It outlives a restart of ncomputerd")
    }

    /// A computer whose network is off has no network card at all, so that QEMU adds none of its own, as on the Mac;
    /// the agent's port is not on the network and stays.
    func testWithItsNetworkOffWindowsHasNoNetworkCard() {
        var machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 4, memoryGiB: 8, architecture: .arm64)
        XCTAssertTrue(machine.arguments().joined(separator: " ").contains("-nic user,model=virtio-net-pci"))
        machine.network = false
        let line = machine.arguments().joined(separator: " ")
        XCTAssertTrue(line.contains("-nic none"), line)
        XCTAssertFalse(line.contains("virtio-net"), line)
        XCTAssertTrue(line.contains("name=org.noodle.agent"))
    }

    /// On an x86_64 machine Windows runs as a PC: QEMU's q35, Hyper-V's enlightenments Windows expects of a virtual
    /// machine, the TPM on its LPC bus, and a VGA adapter where Arm has ramfb.
    func testOnAPCItRunsAsAPC() {
        let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 4, memoryGiB: 8, architecture: .x64)
        let line = machine.arguments().joined(separator: " ")
        XCTAssertTrue(line.contains("-machine q35 -accel kvm -cpu host,hv_relaxed,hv_vapic,hv_spinlocks=0x1fff,hv_time"))
        XCTAssertTrue(line.contains("-device tpm-tis,tpmdev=tpm0"))
        XCTAssertTrue(line.contains("-device VGA,xres=1280,yres=800"))
        XCTAssertFalse(line.contains("ramfb"))
        XCTAssertFalse(line.contains("gic-version"))
        XCTAssertTrue(line.contains("-device virtserialport,bus=serial0.0,chardev=agent,name=org.noodle.agent"), "The agent's port, as on Arm")
        XCTAssertEqual(WindowsArchitecture.x64.qemu, "qemu-system-x86_64")
        XCTAssertEqual(WindowsArchitecture.arm64.qemu, "qemu-system-aarch64")
        #if arch(x86_64)
        XCTAssertEqual(WindowsArchitecture.current, .x64)
        #else
        XCTAssertEqual(WindowsArchitecture.current, .arm64)
        #endif
    }

    /// A PC's Windows is installed with answers for amd64, and its first sign-in adds the VirtIO drivers for amd64.
    func testAPCsWindowsIsSetUpForItsProcessor() async {
        let answers = WindowsSetup.answerFile(password: "Wd-secret", architecture: .x64)
        XCTAssertTrue(answers.contains(#"processorArchitecture="amd64""#))
        XCTAssertFalse(answers.contains("arm64"))
        XCTAssertTrue(WindowsSetup.firstLogon(.x64).contains(#"'\\w11\\amd64$'"#))
        XCTAssertTrue(WindowsSetup.firstLogon(.arm64).contains(#"'\\w11\\ARM64$'"#))
        var staged = ""
        let machine = WindowsMachine(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                     firmware: firmware, cpus: 4, memoryGiB: 8, architecture: .x64)
        await machine.stageDisplayDriver { staged = $0; return ("", 1) }
        XCTAssertTrue(staged.contains(#"viogpudo\w11\amd64\viogpudo.inf"#))
    }

    /// A PC's firmware is OVMF, where Debian, Ubuntu, Fedora, Arch and QEMU itself install it.
    func testAPCsFirmwareIsOVMF() {
        let paths = WindowsFirmware.installed(for: .x64).map(\.code.path)
        XCTAssertTrue(paths.contains("/usr/share/OVMF/OVMF_CODE_4M.fd"))
        XCTAssertTrue(paths.contains("/usr/share/edk2/x64/OVMF_CODE.4m.fd"))
        XCTAssertTrue(paths.contains("/usr/share/qemu/edk2-x86_64-code.fd"))
        XCTAssertTrue(WindowsFirmware.installed(for: .arm64).map(\.code.path).contains("/usr/share/AAVMF/AAVMF_CODE.fd"))
    }

    func testVirtioDisplayNeedsBothTheHostModuleAndAStagedGuestDriver() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 2, memoryGiB: 4, architecture: .arm64)
        let disc = folder.appendingPathComponent("virtio-win.iso")
        func display(_ supported: Bool) -> WindowsMachine.Display {
            machine.display(supportsVirtioGPU: supported, driverDisc: disc)
        }
        XCTAssertEqual(display(true), .framebuffer, "A missing disc does not prevent boot")
        try Data().write(to: disc)
        XCTAssertEqual(display(false), .framebuffer)
        XCTAssertEqual(display(true), .stageDriver(disc))
        let staging = machine.arguments(display: display(true))
        XCTAssertTrue(staging.contains("ramfb"))
        XCTAssertTrue(staging.contains("if=none,id=virtio,media=cdrom,readonly=on,file=\(disc.path)"))

        await machine.stageDisplayDriver { _ in ("Driver rejected", 1) }
        XCTAssertEqual(display(true), .stageDriver(disc), "Retry a failed installation on the next start")
        await machine.stageDisplayDriver { command in
            XCTAssertTrue(command.contains("viogpudo.inf"))
            return ("Restart required", 3010)
        }
        try FileManager.default.removeItem(at: disc)
        XCTAssertEqual(display(true), .virtio)
        let ready = machine.arguments(display: display(true))
        XCTAssertTrue(ready.contains("virtio-gpu-pci,xres=1920,yres=1080"))
        XCTAssertFalse(ready.contains("ramfb"))
        XCTAssertFalse(ready.contains("usb-storage,drive=virtio"))
        XCTAssertEqual(display(false), .framebuffer, "Keep booting if the host loses the module")
    }

    func testWindowsDisplayDefaultsToFullHDUnlessAnOverrideIsSaved() throws {
        var computer = Computer(name: "Windows", kind: .windows)
        func monitorAfterReload() throws -> String? {
            let saved = try JSONEncoder().encode(computer)
            let restored = try JSONDecoder().decode(Computer.self, from: saved)
            let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 2, memoryGiB: 4,
                                         displayMode: restored.windowsDisplayMode)
            return machine.arguments(display: .virtio).first { $0.hasPrefix("virtio-gpu-pci,") }
        }
        XCTAssertNil(computer.windowsDisplayMode, "The default needs no per-computer override")
        XCTAssertEqual(try monitorAfterReload(), "virtio-gpu-pci,xres=1920,yres=1080")
        computer.windowsDisplayMode = .init(width: 2560, height: 1440)
        XCTAssertEqual(try monitorAfterReload(), "virtio-gpu-pci,xres=2560,yres=1440")
    }

    func testInstallingAttachesTheWindowsDriversAndAnswersDiscs() {
        let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 4, memoryGiB: 8)
        let line = machine.arguments(installing: .init(windows: URL(fileURLWithPath: "/d/win.iso"), drivers: URL(fileURLWithPath: "/d/virtio.iso"),
                                                       answers: URL(fileURLWithPath: "/srv/c/1/run/answers.iso"))).joined(separator: " ")
        XCTAssertTrue(line.contains("file=/d/win.iso -device usb-storage,drive=winiso,bootindex=1"))
        XCTAssertTrue(line.contains("file=/d/virtio.iso -device usb-storage,drive=virtio"))
        XCTAssertTrue(line.contains("file=/srv/c/1/run/answers.iso -device usb-storage,drive=answers"))
        XCTAssertFalse(machine.arguments().joined(separator: " ").contains("usb-storage"))
        XCTAssertFalse(line.contains("-no-reboot"))
    }

    /// The base every Windows computer is made from is Windows copied to its disk and stopped at Setup's first
    /// restart, before its first start, as the Mac keeps it; a computer is a thin disk on top of it.
    func testTheBaseStopsAtSetupsFirstRestartAndComputersAreThinDisksOnIt() throws {
        let machine = WindowsMachine(folder: folder, firmware: firmware, cpus: 4, memoryGiB: 8)
        let discs = WindowsMachine.Installation(windows: URL(fileURLWithPath: "/d/win.iso"), drivers: URL(fileURLWithPath: "/d/virtio.iso"),
                                                answers: URL(fileURLWithPath: "/a.iso"))
        XCTAssertTrue(machine.arguments(installing: discs, stopAtRestart: true).contains("-no-reboot"))
        // Its first start takes the drivers and answers discs, not Windows'.
        let firstStart = machine.arguments(installing: discs.firstStart).joined(separator: " ")
        XCTAssertFalse(firstStart.contains("win.iso"))
        XCTAssertTrue(firstStart.contains("virtio.iso"))
        XCTAssertTrue(firstStart.contains("/a.iso"))
        XCTAssertEqual(machine.thinDisk(on: URL(fileURLWithPath: "/data/Windows/Base.qcow2"), gibibytes: 128),
                       ["create", "-q", "-f", "qcow2", "-b", "/data/Windows/Base.qcow2", "-F", "qcow2", "/srv/c/1/disk.qcow2", "128G"])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = WindowsBase(folder: root)
        XCTAssertFalse(base.isCurrent)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in [base.disk, base.variables] { try Data([1]).write(to: file) }
        try base.markCurrent()
        XCTAssertTrue(base.isCurrent)
        try JSONEncoder().encode(["version": WindowsBase.version - 1]).write(to: base.marker)
        XCTAssertFalse(base.isCurrent, "A base made by an older setup is made again")
    }

    /// Windows calibrates its cycle counter once and crashes if a processor moves between an M1's performance and
    /// efficiency cores, so it is kept to the fastest ones; a machine whose cores are all alike is left alone.
    func testItKeepsToThePerformanceCoresWhereTheyDiffer() {
        XCTAssertEqual(PerformanceCores.fastest(maximumFrequencies: [0: 2064000, 1: 2064000, 2: 3228000, 3: 3228000, 4: 3228000]), [2, 3, 4])
        XCTAssertNil(PerformanceCores.fastest(maximumFrequencies: [0: 3000000, 1: 3000000]))
        XCTAssertNil(PerformanceCores.fastest(maximumFrequencies: [:]))
    }

    /// The agent and its setup are Noodle Computer's own files, found beside ncomputerd once installed or in the
    /// checkout it was built from.
    func testTheAgentsFilesAreNoodleComputersOwn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let checkout = root.appendingPathComponent("noodle")
        let guest = checkout.appendingPathComponent("Computer/Resources/Windows/guest")
        try FileManager.default.createDirectory(at: guest, withIntermediateDirectories: true)
        for name in WindowsGuestFiles.names { try Data().write(to: guest.appendingPathComponent(name)) }
        let built = checkout.appendingPathComponent(".build/linux-computer-linux/debug/ncomputerd")
        XCTAssertEqual(WindowsGuestFiles.find(beside: built)?.standardizedFileURL.path, guest.standardizedFileURL.path)
        XCTAssertNil(WindowsGuestFiles.find(beside: root.appendingPathComponent("elsewhere/bin/ncomputerd")))

        let installed = root.appendingPathComponent("opt/ncomputerd")
        let shipped = installed.appendingPathComponent("windows-guest")
        try FileManager.default.createDirectory(at: shipped, withIntermediateDirectories: true)
        for name in WindowsGuestFiles.names { try Data().write(to: shipped.appendingPathComponent(name)) }
        XCTAssertEqual(WindowsGuestFiles.find(beside: installed.appendingPathComponent("ncomputerd"))?.standardizedFileURL.path, shipped.standardizedFileURL.path)
        XCTAssertEqual(WindowsGuestFiles.names, ["NoodleAgent.cs", "setup.ps1", "update.ps1"])
    }

    /// ncomputerd answers a start or stop before the client gives up on it, so the client hears why, not that the
    /// connection timed out.
    @MainActor func testItAnswersStartsAndStopsBeforeTheClientGivesUp() {
        XCTAssertLessThan(QEMUWindows.agentWait.components.seconds, Int64(ComputerOperation.start.timeout - 15))
        XCTAssertLessThan(QEMUWindows.shutdownWait.components.seconds, Int64(ComputerOperation.stop.timeout - 15))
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
        XCTAssertEqual(WindowsFirmware.find(data: data, installed: [(system.appendingPathComponent("QEMU_EFI.fd"), system.appendingPathComponent("QEMU_VARS.fd"))])?.code,
                       own.appendingPathComponent("QEMU_EFI.fd"), "Its own, built to run Windows larger, before a package's")
    }

    /// The firmware Noodle Server Computer brings, in runtime/ beside ncomputerd, comes before a package's; a copy in
    /// ncomputerd's own folder still comes first.
    func testTheFirmwareNcomputerdBringsComesBeforeAPackages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data"), runtime = root.appendingPathComponent("ncomputerd/runtime")
        let system = root.appendingPathComponent("edk2"), brought = runtime.appendingPathComponent("firmware")
        for folder in [system, brought] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["QEMU_EFI.fd", "QEMU_VARS.fd"] { try Data([1]).write(to: folder.appendingPathComponent(name)) }
        }
        let installed = [(system.appendingPathComponent("QEMU_EFI.fd"), system.appendingPathComponent("QEMU_VARS.fd"))]
        XCTAssertEqual(WindowsFirmware.find(data: data, runtime: runtime, installed: installed)?.code, brought.appendingPathComponent("QEMU_EFI.fd"))
        XCTAssertEqual(WindowsFirmware.find(data: data, runtime: runtime, installed: installed)?.variables, brought.appendingPathComponent("QEMU_VARS.fd"))

        let own = data.appendingPathComponent("Firmware")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        for name in ["QEMU_EFI.fd", "QEMU_VARS.fd"] { try Data([2]).write(to: own.appendingPathComponent(name)) }
        XCTAssertEqual(WindowsFirmware.find(data: data, runtime: runtime, installed: installed)?.code, own.appendingPathComponent("QEMU_EFI.fd"))
    }

    /// QEMU, qemu-img and swtpm come from runtime/ beside ncomputerd when Noodle Server Computer brings them, before
    /// any the system has.
    @MainActor func testQEMUComesFromTheRuntimeNcomputerdBrings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("runtime"), bin = runtime.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let qemu = bin.appendingPathComponent("qemu-img")
        XCTAssertNotEqual(QEMUWindows.program("qemu-img", runtime: runtime), qemu.path)
        try Data("#!/bin/sh\n".utf8).write(to: qemu)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: qemu.path)
        XCTAssertEqual(QEMUWindows.program("qemu-img", runtime: runtime), qemu.path)
        let shell = try XCTUnwrap(QEMUWindows.program("sh", runtime: runtime))
        XCTAssertFalse(shell.hasPrefix(runtime.path), "What it does not bring is the system's")
    }

    /// QEMU kept to the performance cores is still the QEMU ncomputerd brings: taskset is given its path, not its name
    /// for taskset to look up on its own.
    @MainActor func testQEMUKeptToTheFastCoresIsTheOneNcomputerdBrings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("runtime"), bin = runtime.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let qemu = bin.appendingPathComponent("qemu-system-aarch64")
        try Data("#!/bin/sh\n".utf8).write(to: qemu)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: qemu.path)
        XCTAssertEqual(QEMUWindows.qemuCommand(["-name", "w"], cores: [2, 3], architecture: .arm64, runtime: runtime),
                       ["taskset", "-c", "2,3", qemu.path, "-name", "w"])
        XCTAssertEqual(QEMUWindows.qemuCommand(["-name", "w"], cores: nil, architecture: .arm64, runtime: runtime), ["qemu-system-aarch64", "-name", "w"],
                       "Started directly, it is looked up as every program is")
    }

    /// A computer remembers the firmware it last ran on; one moving to another, or never remembered, has Windows'
    /// display layout cleared once, so its desktop fills the new firmware's screen.
    func testMovingToOtherFirmwareClearsWindowsDisplayLayoutOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let code = folder.appendingPathComponent("QEMU_EFI.fd"), variables = folder.appendingPathComponent("QEMU_VARS.fd")
        try Data([1, 2, 3]).write(to: code); try Data([0]).write(to: variables)
        let firmware = WindowsFirmware(code: code, variables: variables)
        let computer = folder.appendingPathComponent("computer")
        try FileManager.default.createDirectory(at: computer, withIntermediateDirectories: true)

        XCTAssertTrue(firmware.isNew(to: computer), "Never remembered")
        try firmware.remember(in: computer)
        XCTAssertFalse(firmware.isNew(to: computer))
        try Data([4, 5, 6]).write(to: code)
        XCTAssertTrue(firmware.isNew(to: computer), "Other firmware")
        XCTAssertEqual(WindowsDisplay.clearLayout,
                       #"reg delete HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Configuration /f & reg delete HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Connectivity /f"#)
    }

    func testTheAnswersMakeTheAccountAndTheFirstSignInStartsNoodleComputersAgent() {
        let answers = WindowsSetup.answerFile(password: "Wd-secret")
        XCTAssertTrue(answers.contains("<Name>agent</Name>"))
        XCTAssertTrue(answers.contains("<Value>Wd-secret</Value>"))
        XCTAssertTrue(answers.contains("<AutoLogon>"))
        XCTAssertFalse(answers.contains("LogonCount"), "It signs in at every start, as the Mac's does: the agent starts at sign-in")
        XCTAssertFalse(answers.contains("@PASSWORD@"))
        XCTAssertTrue(answers.contains("<ComputerName>*</ComputerName>"), "Each computer made from the base names itself")
        XCTAssertTrue(WindowsSetup.answerFile(password: "Wd-secret", architecture: .arm64).contains(#"processorArchitecture="arm64""#))
        XCTAssertTrue(WindowsSetup.firstLogon().contains("C:\\noodle\\setup.ps1"), "Noodle Computer's own setup, as on the Mac")
        XCTAssertTrue(WindowsSetup.firstLogon().contains("NoodleAgent.cs"))
        XCTAssertFalse(WindowsSetup.firstLogon().contains("OpenSSH"))
    }

    /// A download left as a link to a file that has gone, as when the folder it pointed into was removed, is missing:
    /// the link goes, so the download can take its name, and no installation disc is looked for through one.
    func testALinkToAFileThatHasGoneIsMissing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gone = folder.appendingPathComponent("virtio-win.iso"), kept = folder.appendingPathComponent("Windows.iso")
        try FileManager.default.createSymbolicLink(atPath: gone.path, withDestinationPath: "/nowhere/virtio-win.iso")
        try Data("disc".utf8).write(to: folder.appendingPathComponent("real.iso"))
        try FileManager.default.createSymbolicLink(at: kept, withDestinationURL: folder.appendingPathComponent("real.iso"))

        XCTAssertFalse(QEMUWindows.usable(gone))
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: gone.path), "The link is gone, so its name is free")
        XCTAssertTrue(QEMUWindows.usable(kept), "A link to a file that is there is used")
    }

    /// Reaching Windows' agent never waits on QEMU: while it takes no more connections, as while another is open,
    /// trying says so at once and is tried again later, rather than holding up everything ncomputerd does.
    func testReachingTheAgentNeverWaitsOnASocketThatTakesNoMore() throws {
        let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent("a-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("agent.sock")
        let listener = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.path.utf8)) }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 0), 0)  // Never accepted: its queue fills, as QEMU's does with one connection open.

        let done = DispatchSemaphore(value: 0)
        let results = Results()
        Thread {
            for _ in 0..<4 { results.add(QEMUWindows.connectSocket(path)) }
            done.signal()
        }.start()
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success, "Connecting waited on QEMU")
        XCTAssertTrue(results.all.contains(nil), "Once its queue is full, it says so")
        results.all.compactMap { $0 }.forEach { close($0) }
    }
}

private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int32?] = []
    func add(_ value: Int32?) { lock.withLock { values.append(value) } }
    var all: [Int32?] { lock.withLock { values } }
}
