// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import Glibc

/// Windows 11 under QEMU and KVM on this machine, for its processor: as the windev script runs it on an Asahi Mac, and
/// as a PC on an x86_64 machine. The Windows and VirtIO driver discs are made once in ncomputerd's `Downloads` folder
/// and shared by every Windows computer.
@MainActor public final class QEMUWindows: AgentHost {
    private let data: URL
    private var downloads: URL { data.appendingPathComponent("Downloads", isDirectory: true) }
    private var driverDisc: URL { downloads.appendingPathComponent("virtio-win.iso") }
    private static let tools = [WindowsArchitecture.current.qemu, "qemu-img", "swtpm", "xorriso", "wimlib-imagex", "bsdtar", "curl", "sha1sum"]
    /// Noodle Computer's agent for Windows and its setup, the Mac's own files.
    private let guest: URL?
    private static let drivers = URL(string: "https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso")!

    /// Where the screens of the Windows it runs are written while someone watches: somewhere in memory, as under /run.
    let screens: URL?

    public init(data: URL, guest: URL? = WindowsGuestFiles.current, screens: URL? = nil) {
        self.data = data; self.guest = guest; self.screens = screens
    }

    /// How long a start waits for the agent, and a stop for Windows to shut down: shorter than a client waits for
    /// either, so it hears why rather than that its connection timed out.
    static let agentWait: Duration = .seconds(150)
    static let shutdownWait: Duration = .seconds(140)

    public func unavailable() -> String? {
        guard access("/dev/kvm", R_OK | W_OK) == 0 else { return "This machine has no KVM that Noodle Computer may use, which Windows needs." }
        let missing = Self.tools.filter { Self.program($0) == nil }
        guard missing.isEmpty else { return "Windows needs \(missing.joined(separator: ", ")) installed on this machine." }
        guard guest != nil else { return "Windows needs Noodle Computer's agent for it, in windows-guest beside ncomputerd." }
        guard WindowsFirmware.find(data: data) != nil else {
            let package = WindowsArchitecture.current == .arm64 ? "edk2's for Arm" : "OVMF"
            return "Windows needs UEFI firmware: install \(package), or put QEMU_EFI.fd and QEMU_VARS.fd in \(data.appendingPathComponent("Firmware").path)."
        }
        return nil
    }

    public func install(_ computer: Computer, in folder: URL,
                        progress: @escaping @MainActor (String) -> Void) async throws -> WindowsAgent {
        guard let firmware = WindowsFirmware.find(data: data), let guest else { throw ComputerError(unavailable() ?? "Windows cannot run here.") }
        let (machine, drivers) = try await QEMUBases(data: data, system: .windows).install { destination in
            try await make(WindowsBase(folder: destination), firmware: firmware, guest: guest, progress: progress)
        } attach: { source in
            let base = WindowsBase(folder: source)
            let (_, drivers) = try await media(progress: progress, windows: false)

            progress("Setting up Windows")
            var machine = WindowsMachine(folder: folder, firmware: firmware, cpus: computer.cpuCount, memoryGiB: computer.memoryGiB,
                                         displayMode: computer.windowsDisplayMode)
            machine.network = computer.networkEnabled
            for directory in [machine.run, machine.tpm] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
            // New files there, the disk among them, skip a copy-on-write file system's copying.
            _ = try? await Self.run("chattr", ["+C", folder.path])
            try await Self.run("qemu-img", machine.thinDisk(on: base.disk, gibibytes: computer.diskGiB))
            try? FileManager.default.removeItem(at: machine.variables)
            try FileManager.default.copyItem(at: base.variables, to: machine.variables)
            // The account's password is the base's, kept for whoever needs to sign in themselves; bots use the agent.
            if let password = FileManager.default.contents(atPath: base.password.path) {
                _ = FileManager.default.createFile(atPath: folder.appendingPathComponent("password").path, contents: password, attributes: [.posixPermissions: 0o600])
            }
            return (machine, drivers)
        }
        let answers = try await answersDisc(in: machine.run, guest: guest, answerFile: nil)
        try await launch(machine, installing: .init(windows: nil, drivers: drivers, answers: answers))
        // Windows' own first start, then the first sign-in that sets up Noodle Computer's agent.
        let agent = try await reach(machine, within: .seconds(60 * 60))
        try? FileManager.default.removeItem(at: answers)
        await machine.stageDisplayDriver { try await agent.run($0) }
        // Setup boots on the firmware adapter. Finish setup on the new monitor before offering the desktop.
        if await displayForStart(machine) == .virtio {
            await stop(in: folder)
            return try await start(computer, in: folder)
        }
        return try await settle(agent, machine)
    }

    /// Windows copied to the base's disk: Setup runs from Microsoft's disc with the answers, and QEMU stops at its
    /// first restart, before Windows' first start.
    private func make(_ base: WindowsBase, firmware: WindowsFirmware, guest: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        let (windows, drivers) = try await media(progress: progress, windows: true)
        guard let windows else { throw ComputerError("Windows' install disc is missing.") }
        progress("Installing Windows")
        // One left making the base when ncomputerd stopped is turned off: this one starts again.
        let staging = WindowsBase(folder: data.appendingPathComponent("Windows")).staging
        let file = staging.appendingPathComponent("run/qemu.pid")
        if let pid = Self.running(file) {
            try? await QEMUMonitor.send(staging.appendingPathComponent("run/qmp.sock"), "quit")
            if Self.running(file) == pid { kill(pid, SIGKILL) }
        }
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let machine = WindowsMachine(folder: staging, firmware: firmware, cpus: min(6, max(2, ProcessInfo.processInfo.activeProcessorCount)),
                                     memoryGiB: Computer.defaultWindowsMemoryGiB())
        for directory in [machine.run, machine.tpm] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        _ = try? await Self.run("chattr", ["+C", base.folder.path])
        try FileManager.default.copyItem(at: firmware.variables, to: machine.variables)
        try await Self.run("qemu-img", ["create", "-q", "-f", "qcow2", machine.disk.path, "128G"])
        let password = Self.password()
        guard FileManager.default.createFile(atPath: base.password.path, contents: Data(password.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ComputerError("Cannot keep the Windows password.")
        }
        let answers = try await answersDisc(in: machine.run, guest: guest, answerFile: WindowsSetup.answerFile(password: password))
        try await launch(machine, installing: .init(windows: windows, drivers: drivers, answers: answers), stopAtRestart: true)
        // A disc made without Microsoft's no-prompt boot file waits for a key to boot from it, for a few seconds right
        // after the firmware starts. It is pressed then and only then: a press once Setup shows lands on its links
        // and buttons, Cancel among them.
        for _ in 0..<12 {
            try? await Task.sleep(for: .seconds(1))
            try? await QEMUMonitor.send(machine.monitor, "human-monitor-command", ["command-line": "sendkey ret"])
        }
        let deadline = ContinuousClock.now + .seconds(2 * 60 * 60)
        while isRunning(in: staging) {
            guard ContinuousClock.now < deadline else {
                await stop(in: staging)
                throw ComputerError("Windows did not finish copying itself in two hours.")
            }
            try await Task.sleep(for: .seconds(5))
        }
        // Stopped by itself at Setup's restart, Windows on the disk; a few gigabytes at least, not an empty disk.
        let size = ((try? FileManager.default.attributesOfItem(atPath: machine.disk.path))?[.size] as? Int) ?? 0
        guard size > 4 << 30 else { throw ComputerError("Windows Setup stopped before it copied Windows.") }
        for (from, to) in [(machine.disk, base.disk), (machine.variables, base.variables)] {
            try FileManager.default.moveItem(at: from, to: to)
        }
        try base.markCurrent()
        try? FileManager.default.removeItem(at: staging)
    }

    /// The disc a computer's first start reads: Noodle Computer's agent and its setup, the first sign-in's script,
    /// and when the base is made, the answers.
    private func answersDisc(in run: URL, guest: URL, answerFile: String?) async throws -> URL {
        let answers = run.appendingPathComponent("answers", isDirectory: true)
        try? FileManager.default.removeItem(at: answers)
        try FileManager.default.createDirectory(at: answers, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: answers) }
        if let answerFile { try answerFile.write(to: answers.appendingPathComponent("autounattend.xml"), atomically: true, encoding: .utf8) }
        try WindowsSetup.firstLogon().write(to: answers.appendingPathComponent("noodle-setup.ps1"), atomically: true, encoding: .utf8)
        for name in WindowsGuestFiles.names {
            try FileManager.default.copyItem(at: guest.appendingPathComponent(name), to: answers.appendingPathComponent(name))
        }
        let disc = run.appendingPathComponent("answers.iso")
        try? FileManager.default.removeItem(at: disc)
        try await Self.run("xorriso", ["-as", "mkisofs", "-quiet", "-J", "-R", "-V", "NOODLE_SETUP", "-o", disc.path, answers.path])
        return disc
    }

    /// A password for the account, which only someone signing in themselves would need.
    static func password() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        return "Nd-" + String((0..<20).map { _ in letters.randomElement()! })
    }

    public func start(_ computer: Computer, in folder: URL) async throws -> WindowsAgent {
        guard let firmware = WindowsFirmware.find(data: data) else { throw ComputerError(unavailable() ?? "Windows cannot run here.") }
        let machine = try prepare(computer, in: folder, firmware: firmware)
        let display = await displayForStart(machine)
        try await launch(machine, installing: nil, display: display)
        let agent = try await reach(machine, within: Self.agentWait)
        if case .stageDriver = display {
            await machine.stageDisplayDriver { try await agent.run($0) }
        }
        if display == .virtio { return agent }
        return try await settle(agent, machine)
    }

    private func displayForStart(_ machine: WindowsMachine) async -> WindowsMachine.Display {
        machine.display(supportsVirtioGPU: await Self.hasVirtioGPU(machine.architecture.qemu), driverDisc: driverDisc)
    }

    /// Whether `qemu` has virtio's GPU, which not every build has.
    static func hasVirtioGPU(_ qemu: String) async -> Bool {
        // Some QEMU builds exit successfully even when help says the optional device is missing.
        let help = try? await output(qemu, ["-device", "virtio-gpu-pci,help"])
        return help.map { String(decoding: $0, as: UTF8.self).contains("virtio-gpu-pci options:") } ?? false
    }

    /// Windows on firmware it has not run on before keeps the display layout of the last, as a base installed at
    /// 800x600 does on firmware that shows 1280x800: its desktop takes part of the screen. Its layout is cleared once
    /// and Windows restarted, so it fills the screen; then the firmware is remembered.
    private func settle(_ agent: WindowsAgent, _ machine: WindowsMachine) async throws -> WindowsAgent {
        guard machine.firmware.isNew(to: machine.folder) else { return agent }
        do {
            let (output, status) = try await agent.run(WindowsDisplay.clearLayout)
            print("ncomputerd: Windows on new firmware: its display layout was cleared (\(status)): \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
            try await agent.restart()
        } catch {
            // Its desktop stays as it is, in part of the screen; nothing else depends on it.
            print("ncomputerd: could not clear Windows' display layout: \(error.localizedDescription)")
            return agent
        }
        try? machine.firmware.remember(in: machine.folder)
        // The connection stays open through Windows' restart, and its agent says hello again on it, as on the Mac;
        // QEMU takes no second one meanwhile.
        let deadline = ContinuousClock.now + Self.agentWait
        while ContinuousClock.now < deadline {
            guard isRunning(in: machine.folder) else { throw ComputerError("Windows stopped.") }
            if agent.hello != nil { return agent }
            agent.ping()
            try await Task.sleep(for: .seconds(3))
        }
        throw ComputerError("Windows restarted to fill its screen, but Noodle Computer's agent in it did not answer. Stop the computer and start it again.")
    }

    public func awaitInstallation(in folder: URL) async throws -> WindowsAgent {
        guard let firmware = WindowsFirmware.find(data: data) else { throw ComputerError(unavailable() ?? "Windows cannot run here.") }
        return try await reach(WindowsMachine(folder: folder, firmware: firmware, cpus: 1, memoryGiB: 1), within: .seconds(60 * 60))
    }

    public func growDisk(in folder: URL, to gibibytes: Int) async throws {
        try await Self.run("qemu-img", ["resize", "-q", WindowsMachine.disk(in: folder).path, "\(gibibytes)G"])
    }

    /// The agent's version, from the source it brings, as the Mac reads its own.
    public var agentVersion: String? { guest.flatMap(WindowsGuestAgent.version(in:)) }

    /// As on the Mac, through the same steps: here each file goes through the agent itself.
    public func updateAgent(_ agent: WindowsAgent) async throws {
        guard let guest else { throw ComputerError("Noodle Computer's Windows files are missing.") }
        try await WindowsGuestAgent.update(from: guest, upload: { file, path in
            let data = try Data(contentsOf: file)
            let chunks = AsyncStream<Data> { $0.yield(data); $0.finish() }
            _ = try await agent.write(path, from: chunks, expected: Int64(data.count))
        }, run: { _ = try await agent.run($0) })
    }

    public func screen(in folder: URL) -> (any MachineScreen)? {
        guard let screens, isRunning(in: folder) else { return nil }
        return QEMUScreen(monitor: folder.appendingPathComponent("run/qmp.sock"),
                          dump: screens.appendingPathComponent("\(folder.lastPathComponent).ppm"))
    }

    public func isRunning(in folder: URL) -> Bool {
        Self.running(folder.appendingPathComponent("run/qemu.pid")) != nil
    }

    public func connect(in folder: URL) async throws -> WindowsAgent {
        guard let firmware = WindowsFirmware.find(data: data) else { throw ComputerError(unavailable() ?? "Windows cannot run here.") }
        // The machine's own settings do not matter to reach it: only where its sockets are.
        return try await reach(WindowsMachine(folder: folder, firmware: firmware, cpus: 1, memoryGiB: 1), within: Self.agentWait)
    }

    /// Connects to the agent's port through QEMU's socket and waits until the agent says hello, asking it to every
    /// few seconds, as it does not know a host connected after it did.
    private func reach(_ machine: WindowsMachine, within limit: Duration) async throws -> WindowsAgent {
        let deadline = ContinuousClock.now + limit
        var agent: WindowsAgent?
        while ContinuousClock.now < deadline {
            guard isRunning(in: machine.folder) else { throw ComputerError("Windows stopped.") }
            if agent == nil, let fd = Self.connectSocket(machine.agentSocket) {
                agent = WindowsAgent(host: FileHandle(fileDescriptor: fd, closeOnDealloc: true), kind: .windows)
            }
            if let agent {
                if agent.hello != nil { return agent }
                agent.ping()
            }
            try await Task.sleep(for: .seconds(3))
        }
        throw ComputerError("Windows is running, but Noodle Computer's agent in it did not answer. If it only just started, try again in a minute; otherwise stop the computer and start it again.")
    }

    public func stop(in folder: URL) async {
        let run = folder.appendingPathComponent("run", isDirectory: true)
        let file = run.appendingPathComponent("qemu.pid")
        guard let pid = Self.running(file) else { return }
        let monitor = run.appendingPathComponent("qmp.sock")
        try? await QEMUMonitor.send(monitor, "system_powerdown")
        let deadline = ContinuousClock.now + Self.shutdownWait
        while ContinuousClock.now < deadline {
            if Self.running(file) != pid { return }
            try? await Task.sleep(for: .seconds(2))
        }
        // Windows did not shut down in time: it is turned off.
        try? await QEMUMonitor.send(monitor, "quit")
        try? await Task.sleep(for: .seconds(2))
        if Self.running(file) == pid { kill(pid, SIGKILL) }
    }

    // MARK: Running

    /// The computer's machine, with its folders and firmware variables ready.
    private func prepare(_ computer: Computer, in folder: URL, firmware: WindowsFirmware) throws -> WindowsMachine {
        var machine = WindowsMachine(folder: folder, firmware: firmware, cpus: computer.cpuCount, memoryGiB: computer.memoryGiB,
                                     displayMode: computer.windowsDisplayMode)
        machine.network = computer.networkEnabled
        for directory in [machine.run, machine.tpm] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        if !FileManager.default.fileExists(atPath: machine.variables.path) {
            try FileManager.default.copyItem(at: firmware.variables, to: machine.variables)
        }
        return machine
    }

    private func launch(_ machine: WindowsMachine, installing: WindowsMachine.Installation?, stopAtRestart: Bool = false,
                        display: WindowsMachine.Display = .framebuffer) async throws {
        guard !isRunning(in: machine.folder) else { throw ComputerError("This computer is running already.") }
        if machine.network { try await Self.checkNetworkRuntime(Self.program(machine.architecture.qemu)) }
        for stale in [machine.monitor, machine.tpmSocket, machine.agentSocket] { try? FileManager.default.removeItem(at: stale) }
        try await Self.startInBackground("swtpm", machine.tpmArguments, log: machine.run.appendingPathComponent("swtpm.log"))
        // A PC's cycle counter is the same on every core: only Arm's Windows is kept to the fastest.
        let cores = machine.architecture == .arm64 && Self.program("taskset") != nil ? PerformanceCores.onThisMachine() : nil
        let command = Self.qemuCommand(machine.arguments(installing: installing, stopAtRestart: stopAtRestart, display: display),
                                       cores: cores, architecture: machine.architecture)
        try await Self.startInBackground(command[0], Array(command.dropFirst()), log: machine.run.appendingPathComponent("qemu.log"))
    }

    /// QEMU with `arguments`, kept to `cores` through taskset when there are any. taskset is given QEMU's path, the one
    /// ncomputerd brings or else the system's, as it would otherwise find the system's alone.
    static func qemuCommand(_ arguments: [String], cores: [Int]?, architecture: WindowsArchitecture,
                            runtime: URL = ContainerTools.runtime(beside: ContainerTools.program)) -> [String] {
        guard let cores, let qemu = program(architecture.qemu, runtime: runtime) else { return [architecture.qemu] + arguments }
        return ["taskset", "-c", cores.map(String.init).joined(separator: ",")] + [qemu] + arguments
    }

    // MARK: The Windows and driver discs

    /// The VirtIO drivers disc and, when `windows`, Windows 11 Pro for Arm's install disc, from `Downloads` or made
    /// there now.
    private func media(progress: @escaping @MainActor (String) -> Void, windows wanted: Bool) async throws -> (windows: URL?, drivers: URL) {
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let drivers = driverDisc
        if !Self.usable(drivers) {
            progress("Downloading Windows drivers")
            try await Self.download(Self.drivers, to: drivers, size: nil, progress: { _ in })
        }
        guard wanted else { return (nil, drivers) }
        let discs = ((try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "iso" && $0.lastPathComponent != drivers.lastPathComponent && Self.usable($0) }
        if let windows = discs.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first { return (windows, drivers) }

        progress("Downloading Windows")
        let cabinet = downloads.appendingPathComponent("products.cab")
        try await Self.run("curl", ["-fsSL", "-o", cabinet.path, WindowsCatalog.productsURL.absoluteString])
        let catalogue = try await Self.output("bsdtar", ["-xOf", cabinet.path, "products.xml"])
        try? FileManager.default.removeItem(at: cabinet)
        let image = try WindowsCatalog.professional(in: catalogue, architecture: WindowsArchitecture.current.catalog)
        let esd = downloads.appendingPathComponent(image.fileName)
        if !FileManager.default.fileExists(atPath: esd.path) {
            let partial = downloads.appendingPathComponent(image.fileName + ".part")
            try await Self.download(image.url, to: partial, size: image.size) { percent in progress("Downloading Windows \(percent)%") }
            progress("Checking the Windows download")
            let sum = String(decoding: try await Self.output("sha1sum", [partial.path]), as: UTF8.self).prefix(40)
            guard sum == image.sha1 else {
                try? FileManager.default.removeItem(at: partial)
                throw ComputerError("The Windows download did not match Microsoft's checksum.")
            }
            try FileManager.default.moveItem(at: partial, to: esd)
        }
        progress("Making the Windows installer")
        let windows = try await installDisc(from: esd)
        try? FileManager.default.removeItem(at: esd)
        return (windows, drivers)
    }

    /// An install disc of Windows 11 Pro from Microsoft's image: its setup files, a boot image and the Pro edition.
    private func installDisc(from esd: URL) async throws -> URL {
        let media = downloads.appendingPathComponent("media", isDirectory: true)
        try? FileManager.default.removeItem(at: media)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: media) }
        let info = String(decoding: try await Self.output("wimlib-imagex", ["info", esd.path]), as: UTF8.self)
        let count = info.split(separator: "\n").first { $0.hasPrefix("Image Count:") }.flatMap { Int($0.split(separator: ":").last!.trimmingCharacters(in: .whitespaces)) } ?? 0
        var professional: Int?
        for index in stride(from: 4, through: count, by: 1) {
            let image = String(decoding: try await Self.output("wimlib-imagex", ["info", esd.path, "\(index)"]), as: UTF8.self)
            if image.split(separator: "\n").contains(where: { $0.range(of: #"^Edition ?ID: *Professional$"#, options: .regularExpression) != nil }) {
                professional = index
                break
            }
        }
        guard let professional else { throw ComputerError("Microsoft's Windows image has no Windows 11 Pro.") }
        let sources = media.appendingPathComponent("sources")
        try await Self.run("wimlib-imagex", ["apply", esd.path, "1", media.path])
        try await Self.run("wimlib-imagex", ["export", esd.path, "2", sources.appendingPathComponent("boot.wim").path, "--compress=LZX"])
        try await Self.run("wimlib-imagex", ["export", esd.path, "3", sources.appendingPathComponent("boot.wim").path, "--boot"])
        let install = sources.appendingPathComponent("install.wim")
        try await Self.run("wimlib-imagex", ["export", esd.path, "\(professional)", install.path, "--compress=LZX"])
        // A CD's file system holds files under 4 GB; Setup reads a split install.swm the same.
        if let size = (try? FileManager.default.attributesOfItem(atPath: install.path))?[.size] as? Int, size >= 4000 << 20 {
            try await Self.run("wimlib-imagex", ["split", install.path, sources.appendingPathComponent("install.swm").path, "3800"])
            try FileManager.default.removeItem(at: install)
        }
        let quiet = "efi/microsoft/boot/efisys_noprompt.bin"
        let boot = FileManager.default.fileExists(atPath: media.appendingPathComponent(quiet).path) ? quiet : "efi/microsoft/boot/efisys.bin"
        let architecture = WindowsArchitecture.current
        let disc = downloads.appendingPathComponent("Windows11-Pro-\(architecture.disc)-\(esd.deletingPathExtension().lastPathComponent).iso")
        let partial = disc.appendingPathExtension("part")
        try await Self.run("xorriso", ["-as", "mkisofs", "-quiet", "-iso-level", "3", "-J", "-joliet-long", "-R", "-V", architecture == .arm64 ? "WIN11_PRO_A64" : "WIN11_PRO_X64",
                                       "-e", boot, "-no-emul-boot", "-o", partial.path, media.path])
        try FileManager.default.moveItem(at: partial, to: disc)
        return disc
    }

    /// Downloads `url` to `file`, picking up where an earlier try stopped, saying how far it got when `size` is known.
    static func download(_ url: URL, to file: URL, size: Int64?, progress: @escaping @MainActor (Int) -> Void) async throws {
        let partial = size == nil ? file.appendingPathExtension("part") : file
        let watch = Task { @MainActor in
            while !Task.isCancelled, let size, size > 0 {
                let done = ((try? FileManager.default.attributesOfItem(atPath: partial.path))?[.size] as? Int64) ?? 0
                progress(Int(min(99, done * 100 / size)))
                try? await Task.sleep(for: .seconds(2))
            }
        }
        defer { watch.cancel() }
        try await Self.run("curl", ["-fsSL", "-C", "-", "-o", partial.path, url.absoluteString])
        if let size {
            let done = ((try? FileManager.default.attributesOfItem(atPath: partial.path))?[.size] as? Int64) ?? 0
            guard done == size else { throw ComputerError("The download is \(done) bytes, not \(size); making the computer again picks it up.") }
        } else {
            try FileManager.default.moveItem(at: partial, to: file)
        }
    }

    /// Whether a download is there to use. One left as a link to a file that has gone, as when the folder it pointed into
    /// was removed, is not, and the link goes, so a new download can take its name.
    nonisolated static func usable(_ file: URL) -> Bool {
        if FileManager.default.fileExists(atPath: file.path) { return true }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil { try? FileManager.default.removeItem(at: file) }
        return false
    }

    /// Use only the network configuration of this runtime, including when a system QEMU is available.
    static func checkNetworkRuntime(_ executable: String?) async throws {
        guard let executable, await Task.detached(operation: {
            guard let sum = try? String(contentsOfFile: executable + ".noodle-v2.sha256", encoding: .utf8) else { return false }
            return ContainerTools.sha256Hex(of: URL(fileURLWithPath: executable)) == sum.trimmingCharacters(in: .whitespacesAndNewlines)
        }).value else {
            throw ComputerError("Install the matching Noodle Server Computer runtime to start a computer with networking.")
        }
    }

    // MARK: Programs

    /// A program: the one ncomputerd brings, as QEMU, else the system's.
    static func program(_ name: String, runtime: URL = ContainerTools.runtime(beside: ContainerTools.program)) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"
        return ([runtime.appendingPathComponent("bin/\(name)").path] + path.split(separator: ":").map { "\($0)/\(name)" }
                + ["/usr/sbin/\(name)", "/sbin/\(name)"])
            .first { access($0, X_OK) == 0 }
    }

    /// Runs a program to its end, throwing what it said when it fails.
    @discardableResult static func run(_ name: String, _ arguments: [String]) async throws -> Data {
        try await output(name, arguments)
    }

    static func output(_ name: String, _ arguments: [String]) async throws -> Data {
        guard let path = program(name) else { throw ComputerError("\(name) is not installed on this machine.") }
        return try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let said = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw ComputerError("\(name) failed\(message.isEmpty ? "" : ": " + String(message.suffix(500)))")
            }
            return data
        }.value
    }

    /// Starts a program that puts itself in the background and keeps running, as swtpm and QEMU do, returning once
    /// the one that launched it is done. What they say goes to `log`: a copy left running would hold a pipe open for
    /// ever, and reading it to its end would never end.
    static func startInBackground(_ name: String, _ arguments: [String], log: URL) async throws {
        guard let path = program(name) else { throw ComputerError("\(name) is not installed on this machine.") }
        try await Task.detached {
            // Spawned and waited for directly: Foundation's Process would wait for the copy left running too.
            let fd = open(log.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw ComputerError("Cannot write \(log.path).") }
            defer { close(fd) }
            var actions = posix_spawn_file_actions_t()
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, fd, 1)
            posix_spawn_file_actions_adddup2(&actions, fd, 2)
            // Nothing else ncomputerd has open: a QEMU that kept a copy of a connection made meanwhile, as to another
            // computer's monitor for a screenshot, would hold that monitor's one connection for as long as it runs.
            posix_spawn_file_actions_addclosefrom_np(&actions, 3)
            let words = ([path] + arguments).map { strdup($0) }
            defer { words.forEach { free($0) } }
            var argv = words + [nil]
            var pid = pid_t()
            let spawned = posix_spawn(&pid, path, &actions, nil, &argv, environ)
            guard spawned == 0 else { throw ComputerError("Cannot start \(name) (\(spawned)).") }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            // Exited by itself, with a code of 0.
            guard status & 0x7f == 0, (status >> 8) & 0xff == 0 else {
                let said = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                throw ComputerError("\(name) failed\(said.isEmpty ? "" : ": " + String(said.suffix(500)))")
            }
        }.value
    }

    /// A process ID can be reused. Match this machine's exact QEMU argument before adopting or stopping it.
    nonisolated static func running(_ file: URL, proc: URL = URL(fileURLWithPath: "/proc")) -> Int32? {
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
              let line = try? Data(contentsOf: proc.appendingPathComponent("\(pid)/cmdline")) else { return nil }
        let words = line.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard let program = words.first, URL(fileURLWithPath: program).lastPathComponent.hasPrefix("qemu-system-"),
              let index = words.firstIndex(of: "-pidfile"), index + 1 < words.count, words[index + 1] == file.path else { return nil }
        return pid
    }

    /// A connection to a local socket, or nil while nothing listens there.
    nonisolated static func connectSocket(_ path: URL) -> Int32? {
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        // Never waits: QEMU takes one connection at a time, and while its queue is full a connect would block
        // whatever called it, all of ncomputerd's work with it. Not now is said at once, and tried again later.
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { close(fd); return nil }
        _ = fcntl(fd, F_SETFL, flags)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }
}

/// QEMU's monitor, QMP: one command at a time over its socket.
enum QEMUMonitor {
    static func send(_ socket: URL, _ command: String, _ arguments: [String: String] = [:]) async throws {
        var message: [String: Any] = ["execute": command]
        if !arguments.isEmpty { message["arguments"] = arguments }
        try await execute(socket, try JSONSerialization.data(withJSONObject: message))
    }

    /// Runs one command, `message` being QMP's JSON for it.
    static func execute(_ socket: URL, _ message: Data) async throws {
        try await Task.detached {
            let fd = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            guard fd >= 0 else { throw ComputerError("Cannot reach the computer's monitor.") }
            defer { close(fd) }
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let path = Array(socket.path.utf8)
            guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ComputerError("The monitor's path is too long.") }
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard connected == 0 else { throw ComputerError("Cannot reach the computer's monitor.") }
            func line() -> Data {
                var data = Data(), byte: UInt8 = 0
                while read(fd, &byte, 1) == 1, byte != 10 { data.append(byte) }
                return data
            }
            // The machine may stop at any moment, closing its end: that fails here.
            _ = line()
            try ComputerConnection.write(Data(#"{"execute":"qmp_capabilities"}"#.utf8) + [10], to: fd)
            _ = line()
            try ComputerConnection.write(message + [10], to: fd)
            // Events may come first; the answer is the line with a return or an error.
            for _ in 0..<20 {
                let reply = line()
                guard !reply.isEmpty, let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] else { return }
                if let error = object["error"] as? [String: Any] { throw ComputerError("The computer's monitor said: \(error["desc"] ?? "no")") }
                if object["return"] != nil { return }
            }
        }.value
    }
}
