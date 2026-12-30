// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import Glibc

/// Ubuntu under QEMU and KVM on this machine, for its processor, as Windows runs: every Ubuntu computer is a thin disk
/// over one base, and bots reach it through Noodle's agent in it.
///
/// The base is made with nobody at the screen, from Canonical's cloud image: cloud-init installs the desktop and the
/// account, runs the agent's setup and restarts into the desktop, where the agent says hello. ncomputerd then cleans
/// cloud-init through the agent, so every computer made from it sets itself up as a new machine, and shuts it down.
@MainActor public final class QEMULinux: AgentHost {
    private let data: URL
    private let guest: URL?
    /// Where the screens of the Ubuntu it runs are written while someone watches: somewhere in memory, as under /run.
    let screens: URL?

    public init(data: URL, guest: URL? = UbuntuGuestFiles.current, screens: URL? = nil) {
        self.data = data; self.guest = guest; self.screens = screens
        // A base left being made when ncomputerd stopped is turned off rather than left holding its memory; the next
        // Linux computer made starts it again.
        Task { @MainActor [weak self] in
            guard let self, self.making == nil else { return }
            await self.turnOff(self.linux.appendingPathComponent("making"))
        }
    }

    /// How long a start waits for the agent, and a stop for Ubuntu to shut down: shorter than a client waits for either,
    /// so it hears why rather than that its connection timed out.
    static let agentWait: Duration = .seconds(150)
    static let shutdownWait: Duration = .seconds(60)
    /// A computer's first start sets it up as a new machine, and grows its disk, before its desktop shows.
    static let firstStartWait: Duration = .seconds(10 * 60)
    private static var tools: [String] { [WindowsArchitecture.current.qemu, "qemu-img", "xorriso", "curl", "sha256sum"] }
    private var linux: URL { data.appendingPathComponent("Linux", isDirectory: true) }

    public func unavailable() -> String? {
        guard access("/dev/kvm", R_OK | W_OK) == 0 else { return "This machine has no KVM that Noodle Computer may use, which Linux needs." }
        let missing = Self.tools.filter { QEMUWindows.program($0) == nil }
        guard missing.isEmpty else { return "Linux needs \(missing.joined(separator: ", ")) installed on this machine." }
        guard guest != nil else { return "Linux needs Noodle's agent for it, in ubuntu-guest beside ncomputerd." }
        guard WindowsFirmware.find(data: data) != nil else {
            let package = WindowsArchitecture.current == .arm64 ? "edk2's for Arm" : "OVMF"
            return "Linux needs UEFI firmware: install \(package), or put QEMU_EFI.fd and QEMU_VARS.fd in \(data.appendingPathComponent("Firmware").path)."
        }
        return nil
    }

    public func install(_ computer: Computer, in folder: URL,
                        progress: @escaping @MainActor (String) -> Void) async throws -> WindowsAgent {
        guard let firmware = WindowsFirmware.find(data: data), let guest else { throw ComputerError(unavailable() ?? "Linux cannot run here.") }
        let base = UbuntuBase.current(in: data)
        try await ensure(base, firmware: firmware, guest: guest, progress: progress)
        progress("Setting up Ubuntu")
        var machine = UbuntuMachine(folder: folder, id: computer.id, firmware: firmware, cpus: computer.cpuCount, memoryGiB: computer.memoryGiB)
        machine.network = computer.networkEnabled
        try FileManager.default.createDirectory(at: machine.run, withIntermediateDirectories: true)
        // The computer's own files skip a copy-on-write file system's copying.
        _ = try? await QEMUWindows.run("chattr", ["+C", folder.path])
        try base.folder.lastPathComponent.write(to: folder.appendingPathComponent("base"), atomically: true, encoding: .utf8)
        try await QEMUWindows.run("qemu-img", machine.thinDisk(on: base.disk, gibibytes: computer.diskGiB))
        try? FileManager.default.removeItem(at: machine.variables)
        try FileManager.default.copyItem(at: base.variables, to: machine.variables)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: machine.variables.path)
        // The account's password is the base's, kept for whoever signs in themselves; bots use the agent.
        if let password = FileManager.default.contents(atPath: base.password.path) {
            FileManager.default.createFile(atPath: folder.appendingPathComponent("password").path, contents: password, attributes: [.posixPermissions: 0o600])
        }
        try await Self.seedDisc(machine.seed, in: machine.run, userData: UbuntuSetup.computerUserData,
                                metaData: UbuntuSetup.metaData(instance: computer.id.uuidString.lowercased(), hostname: UbuntuSetup.hostname(for: computer.name)))
        try await launch(machine)
        return try await reach(machine, within: Self.firstStartWait)
    }

    public func awaitInstallation(in folder: URL) async throws -> WindowsAgent {
        guard let firmware = WindowsFirmware.find(data: data) else { throw ComputerError(unavailable() ?? "Linux cannot run here.") }
        return try await reach(UbuntuMachine(folder: folder, id: UUID(), firmware: firmware, cpus: 1, memoryGiB: 1), within: Self.firstStartWait)
    }

    public func start(_ computer: Computer, in folder: URL) async throws -> WindowsAgent {
        let machine = try machine(for: computer, in: folder)
        try await launch(machine)
        return try await reach(machine, within: Self.agentWait)
    }

    public func connect(in folder: URL) async throws -> WindowsAgent {
        guard let firmware = WindowsFirmware.find(data: data) else { throw ComputerError(unavailable() ?? "Linux cannot run here.") }
        // The machine's own settings do not matter to reach it: only where its sockets are.
        return try await reach(UbuntuMachine(folder: folder, id: UUID(), firmware: firmware, cpus: 1, memoryGiB: 1), within: Self.agentWait)
    }

    public func isRunning(in folder: URL) -> Bool { Self.running(folder.appendingPathComponent("run/qemu.pid")) != nil }

    /// Shuts Ubuntu down through the agent, which no app can hold up; else as the power button does; and turns the
    /// machine off if neither finishes in time.
    public func stop(in folder: URL) async {
        let run = folder.appendingPathComponent("run", isDirectory: true)
        guard let pid = Self.running(run.appendingPathComponent("qemu.pid")) else { return }
        let agent = try? await reach(run.appendingPathComponent("agent.sock"), while: { kill(pid, 0) == 0 }, within: .seconds(20))
        await shutDown(pid, agent: agent, monitor: run.appendingPathComponent("qmp.sock"))
    }

    public func screen(in folder: URL) -> (any MachineScreen)? {
        guard let screens, isRunning(in: folder) else { return nil }
        return QEMUScreen(monitor: folder.appendingPathComponent("run/qmp.sock"),
                          dump: screens.appendingPathComponent("\(folder.lastPathComponent).ppm"))
    }

    /// Grows the stopped computer's disk; cloud-init grows Ubuntu's partition and file system into it at every start.
    public func growDisk(in folder: URL, to gibibytes: Int) async throws {
        try await QEMUWindows.run("qemu-img", ["resize", "-q", folder.appendingPathComponent("disk.qcow2").path, "\(gibibytes)G"])
    }

    /// TODO: The agent in Ubuntu comes with its base and is not updated in place, as macOS's is not: a newer agent comes
    /// with a new base. Put a newer one in place through the agent itself, as Windows' is, once it changes.
    public var agentVersion: String? { nil }

    public func updateAgent(_ agent: WindowsAgent) async throws {
        throw ComputerError("Noodle's agent in Ubuntu comes with its base and is not updated in place.")
    }

    // MARK: Running

    /// The computer's machine, over the base it was made from.
    private func machine(for computer: Computer, in folder: URL) throws -> UbuntuMachine {
        guard let firmware = WindowsFirmware.find(data: data) else { throw ComputerError(unavailable() ?? "Linux cannot run here.") }
        let name = (try? String(contentsOf: folder.appendingPathComponent("base"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, FileManager.default.fileExists(atPath: UbuntuBase(folder: linux.appendingPathComponent(name)).disk.path) else {
            throw ComputerError("The Ubuntu this computer was made from is gone. Delete the computer and make it again.")
        }
        var machine = UbuntuMachine(folder: folder, id: computer.id, firmware: firmware, cpus: computer.cpuCount, memoryGiB: computer.memoryGiB)
        machine.network = computer.networkEnabled
        return machine
    }

    private func launch(_ machine: UbuntuMachine) async throws {
        guard !isRunning(in: machine.folder) else { throw ComputerError("This computer is running already.") }
        try FileManager.default.createDirectory(at: machine.run, withIntermediateDirectories: true)
        for stale in [machine.monitor, machine.agentSocket] { try? FileManager.default.removeItem(at: stale) }
        let seed = FileManager.default.fileExists(atPath: machine.seed.path) ? machine.seed : nil
        let gpu = await QEMUWindows.hasVirtioGPU(machine.architecture.qemu)
        try await QEMUWindows.startInBackground(machine.architecture.qemu, machine.arguments(seed: seed, virtioGPU: gpu),
                                                log: machine.run.appendingPathComponent("qemu.log"))
    }

    private func reach(_ machine: UbuntuMachine, within limit: Duration) async throws -> WindowsAgent {
        try await reach(machine.agentSocket, while: { [weak self] in self?.isRunning(in: machine.folder) == true }, within: limit)
    }

    /// Connects to the agent's port through QEMU's socket and waits until the agent says hello, asking it to every few
    /// seconds, as it does not know a host connected after it did.
    private func reach(_ socket: URL, while running: () -> Bool, within limit: Duration) async throws -> WindowsAgent {
        let deadline = ContinuousClock.now + limit
        var agent: WindowsAgent?
        while ContinuousClock.now < deadline {
            guard running() else { throw ComputerError("Ubuntu stopped.") }
            if agent == nil, let fd = QEMUWindows.connectSocket(socket) {
                agent = WindowsAgent(host: FileHandle(fileDescriptor: fd, closeOnDealloc: true))
            }
            if let agent {
                if agent.hello != nil { return agent }
                agent.ping()
            }
            try await Task.sleep(for: .seconds(3))
        }
        throw ComputerError("Ubuntu is running, but Noodle's agent in it did not answer. If it only just started, try again in a minute; otherwise stop the computer and start it again.")
    }

    /// Whether Ubuntu shut down by itself, rather than had its machine turned off.
    @discardableResult private func shutDown(_ pid: Int32, agent: WindowsAgent?, monitor: URL) async -> Bool {
        if let agent {
            // The answer may not come before Ubuntu goes, so it is not waited for.
            Task { _ = try? await agent.call(20) }
            let gone = await Self.ends(pid, within: Self.shutdownWait)
            agent.disconnected("Ubuntu shut down.")
            if gone { return true }
        }
        try? await QEMUMonitor.send(monitor, "system_powerdown")
        if await Self.ends(pid, within: .seconds(60)) { return true }
        try? await QEMUMonitor.send(monitor, "quit")
        try? await Task.sleep(for: .seconds(2))
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        return false
    }

    private func turnOff(_ folder: URL) async {
        let run = folder.appendingPathComponent("run", isDirectory: true)
        guard let pid = Self.running(run.appendingPathComponent("qemu.pid")) else { return }
        try? await QEMUMonitor.send(run.appendingPathComponent("qmp.sock"), "quit")
        if !(await Self.ends(pid, within: .seconds(5))) { kill(pid, SIGKILL) }
    }

    private static func ends(_ pid: Int32, within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return kill(pid, 0) != 0
    }

    /// The QEMU whose process id `file` holds, while it runs.
    private static func running(_ file: URL) -> Int32? {
        guard let pid = QEMUWindows.number(in: file), kill(pid_t(pid), 0) == 0,
              let command = try? String(contentsOfFile: "/proc/\(pid)/cmdline", encoding: .utf8), command.contains("qemu-system") else { return nil }
        return pid_t(pid)
    }

    /// cloud-init's disc: `user-data` and `meta-data`, and `files` beside them, labelled as cloud-init looks for it.
    private static func seedDisc(_ disc: URL, in run: URL, userData: String, metaData: String, files: [URL] = []) async throws {
        let folder = run.appendingPathComponent("seed", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try userData.write(to: folder.appendingPathComponent("user-data"), atomically: true, encoding: .utf8)
        try metaData.write(to: folder.appendingPathComponent("meta-data"), atomically: true, encoding: .utf8)
        for file in files { try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent)) }
        try? FileManager.default.removeItem(at: disc)
        try await QEMUWindows.run("xorriso", ["-as", "mkisofs", "-quiet", "-J", "-R", "-V", "cidata", "-o", disc.path, folder.path])
    }

    // MARK: The base

    /// Makes the base unless a current one is there; a second computer made meanwhile waits for the same one.
    private var making: Task<Void, Error>?
    private func ensure(_ base: UbuntuBase, firmware: WindowsFirmware, guest: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        if base.isCurrent { return }
        if let making { return try await making.value }
        let task = Task { try await self.make(base, firmware: firmware, guest: guest, progress: progress) }
        making = task
        defer { making = nil }
        try await task.value
    }

    private func make(_ base: UbuntuBase, firmware: WindowsFirmware, guest: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        if let free = (try? FileManager.default.attributesOfFileSystem(forPath: data.path))?[.systemFreeSize] as? NSNumber {
            try UbuntuBase.checkRoom(available: free.int64Value)
        }
        let image = try await download(progress: progress)
        progress("Installing Ubuntu")
        let staging = linux.appendingPathComponent("making", isDirectory: true)
        // One left making the base when ncomputerd stopped is turned off: this one starts again.
        await turnOff(staging)
        try? FileManager.default.removeItem(at: staging)
        var machine = UbuntuMachine(folder: staging, id: UUID(), firmware: firmware,
                                    cpus: min(4, max(2, ProcessInfo.processInfo.activeProcessorCount)), memoryGiB: 4)
        machine.keepsConsole = true
        let password = QEMUWindows.password()
        do {
            try FileManager.default.createDirectory(at: machine.run, withIntermediateDirectories: true)
            _ = try? await QEMUWindows.run("chattr", ["+C", staging.path])
            try FileManager.default.copyItem(at: firmware.variables, to: machine.variables)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: machine.variables.path)
            try await QEMUWindows.run("qemu-img", ["convert", "-q", "-O", "qcow2", image.path, machine.disk.path])
            try await QEMUWindows.run("qemu-img", ["resize", "-q", machine.disk.path, "\(UbuntuBase.diskGiB)G"])
            try await Self.seedDisc(machine.seed, in: machine.run, userData: UbuntuSetup.baseUserData(password: password),
                                    metaData: UbuntuSetup.metaData(instance: "noodle-base-\(UbuntuBase.version)", hostname: "ubuntu"),
                                    files: UbuntuGuestFiles.names.map { guest.appendingPathComponent($0) })
            try await launch(machine)
            // The desktop's packages come from Ubuntu's archive, then it restarts into the desktop; a setup that failed
            // turns it off instead.
            let agent: WindowsAgent
            do { agent = try await reach(machine, within: .seconds(90 * 60)) } catch {
                guard isRunning(in: staging) else { throw ComputerError("Ubuntu's setup failed and it turned itself off; ncomputerd's log shows the end of its console.") }
                throw error
            }
            progress("Finishing Ubuntu")
            let (said, status) = try await agent.run("sudo -n cloud-init clean --logs --machine-id")
            guard status == 0 else { throw ComputerError("Ubuntu's setup could not be finished: \(said.trimmingCharacters(in: .whitespacesAndNewlines))") }
            guard let pid = Self.running(machine.processFile) else { throw ComputerError("Ubuntu stopped before it was set up.") }
            // One turned off rather than shut down may not have written all its disk, so it is not kept.
            guard await shutDown(pid, agent: agent, monitor: machine.monitor) else { throw ComputerError("Ubuntu did not shut down after its setup, so it was not kept.") }
        } catch {
            // What its console said last, for whoever looks into it; then nothing of it is left taking space.
            let console = (try? String(contentsOf: machine.console, encoding: .utf8)) ?? ""
            print("ncomputerd: Ubuntu's setup stopped; its console last said:\n\(console.suffix(2000))")
            await turnOff(staging)
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        try? FileManager.default.removeItem(at: base.folder)
        try FileManager.default.createDirectory(at: base.folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: machine.disk, to: base.disk)
        try FileManager.default.moveItem(at: machine.variables, to: base.variables)
        try base.finish(password: password)
        try? FileManager.default.removeItem(at: staging)
        try? FileManager.default.removeItem(at: image)
    }

    /// The release's current cloud image for this machine, in `Downloads`, downloaded and checked against Canonical's
    /// sums there now if it is not.
    private func download(progress: @escaping @MainActor (String) -> Void) async throws -> URL {
        let downloads = data.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let name = UbuntuRelease.image(for: .current)
        let image = downloads.appendingPathComponent(name)
        if QEMUWindows.usable(image) { return image }
        progress("Downloading Ubuntu")
        let sums = String(decoding: try await QEMUWindows.output("curl", ["-fsSL", UbuntuRelease.folder.appendingPathComponent("SHA256SUMS").absoluteString]), as: UTF8.self)
        guard let expected = UbuntuRelease.sum(of: name, in: sums) else { throw ComputerError("Canonical's list of Ubuntu images has no \(name).") }
        // Downloaded to a name of its own, which becomes the image's once it is checked.
        let partial = downloads.appendingPathComponent(name + ".unchecked")
        // One left unchecked by an ncomputerd that stopped would block the download's own from taking its name.
        try? FileManager.default.removeItem(at: partial)
        try await QEMUWindows.download(UbuntuRelease.folder.appendingPathComponent(name), to: partial, size: nil) { _ in }
        progress("Checking the Ubuntu download")
        let sum = String(decoding: try await QEMUWindows.output("sha256sum", [partial.path]), as: UTF8.self).prefix(64)
        guard sum == expected else {
            try? FileManager.default.removeItem(at: partial)
            throw ComputerError("The Ubuntu download did not match Canonical's checksum.")
        }
        try FileManager.default.moveItem(at: partial, to: image)
        return image
    }
}
