// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ProgressText
import ComputerCore
import ComputerService
import Foundation
import Glibc

/// macOS on an Apple silicon Mac running Linux, under reims' QEMU and its vmapple machine, as Windows runs under
/// QEMU: every macOS computer is a thin disk over one base, and bots reach it through Noodle's agent in it.
///
/// The base is made with nobody at the screen. reims-ctl restores Apple's macOS and starts it the first time, which
/// only it can finish, then ncomputerd goes through Setup Assistant from steps recorded for the release it pins
/// (MacOSSetup), puts the agent in place through Terminal, and shuts it down. Computers then run on ncomputerd's own
/// QEMU command, with reims' settled bundle for the base.
/// TODO: macOS cannot update itself in an Apple silicon virtual machine. A newer macOS is a new base, made from a newer
/// pinned release; `reims-ctl upgrade` could bring an existing computer's disk up instead.
/// TODO: Make the base on a CI runner and download it, once a runner can run these machines: none can yet.
@MainActor public final class QEMUMacOS: AgentHost {
    private let data: URL
    private let guest: URL?
    private let runtimeFolder: URL
    /// Where the screens of the macOS it runs are written while someone watches: somewhere in memory, as under /run.
    let screens: URL?

    /// `runtime` is where ncomputerd's runtime is, beside it unless given.
    public init(data: URL, guest: URL? = MacOSGuestFiles.current, screens: URL? = nil, runtime: URL? = nil) {
        self.data = data; self.guest = guest; self.screens = screens
        self.runtimeFolder = runtime ?? ContainerTools.runtime(beside: ContainerTools.program)
    }

    /// How long a start waits for the agent, and a stop for macOS to shut down: shorter than a client waits for
    /// either, so it hears why rather than that its connection timed out.
    static let agentWait: Duration = .seconds(150)
    static let shutdownWait: Duration = .seconds(100)
    /// Apple's licence lets a Mac run two macOS virtual machines besides its own system.
    static let licensed = 2
    static let atLimit = "Two macOS computers are running already, as many as Apple's licence lets one Mac run. Stop one, then try again."

    private var runtime: MacOSRuntime? { MacOSRuntime.find(runtime: runtimeFolder, data: data) }
    private var macOS: URL { data.appendingPathComponent("macOS", isDirectory: true) }
    private var reimsFolder: URL { macOS.appendingPathComponent("reims", isDirectory: true) }

    public func unavailable() -> String? {
        #if arch(arm64)
        let compatible = (try? Data(contentsOf: URL(fileURLWithPath: "/proc/device-tree/compatible"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard compatible.contains("apple,arm-platform") else { return "macOS runs only on an Apple silicon Mac running Linux." }
        guard access("/dev/kvm", R_OK | W_OK) == 0 else { return "This machine has no KVM that Noodle Computer may use, which macOS needs." }
        guard access("/dev/udmabuf", R_OK | W_OK) == 0 else {
            return "macOS's screen needs /dev/udmabuf: load the udmabuf module, and let ncomputerd's account open it, as the kvm group may."
        }
        // TODO: Linux 7.2 and earlier keep udmabuf's buffers to 64 MB unless told otherwise, too few for macOS's
        // screen; 7.3 has no limit. Drop this once Asahi's kernels are all 7.3 or later.
        if let said = try? String(contentsOfFile: "/sys/module/udmabuf/parameters/size_limit_mb", encoding: .utf8),
           let limit = Int(said.trimmingCharacters(in: .whitespacesAndNewlines)), limit <= 64 {
            return "macOS's screen needs udmabuf to allow more than 64 MB: set its size_limit_mb to 2048, or use Linux 7.3 or later."
        }
        guard runtime != nil else { return "macOS needs what Noodle Server Computer brings to run it on Apple silicon, in runtime/macos beside ncomputerd." }
        guard guest != nil else { return "macOS needs Noodle's agent for it, in macos-guest beside ncomputerd." }
        let missing = ["qemu-img", "curl", "sha1sum", "tar", "env"].filter { QEMUWindows.program($0) == nil }
        guard missing.isEmpty else { return "macOS needs \(missing.joined(separator: ", ")) installed on this machine." }
        return nil
        #else
        return "macOS runs only on an Apple silicon Mac running Linux."
        #endif
    }

    public func install(_ computer: Computer, in folder: URL,
                        progress: @escaping @MainActor (String) -> Void) async throws -> WindowsAgent {
        guard let runtime, let guest else { throw ComputerError(unavailable() ?? "macOS cannot run here.") }
        let base = MacOSBase.current(in: data)
        try await ensure(base, runtime: runtime, guest: guest, progress: progress)
        progress("Setting up macOS")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("run"), withIntermediateDirectories: true)
        // The computer's own files skip a copy-on-write file system's copying.
        _ = try? await QEMUWindows.run("chattr", ["+C", folder.path])
        try base.folder.lastPathComponent.write(to: folder.appendingPathComponent("base"), atomically: true, encoding: .utf8)
        let machine = try machine(for: computer, in: folder)
        try await QEMUWindows.run("qemu-img", machine.thinDisk)
        try? FileManager.default.removeItem(at: machine.aux)
        try FileManager.default.copyItem(at: base.aux, to: machine.aux)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: machine.aux.path)
        // The account's password is the base's, kept for whoever signs in themselves; bots use the agent.
        if let password = FileManager.default.contents(atPath: base.password.path) {
            FileManager.default.createFile(atPath: folder.appendingPathComponent("password").path, contents: password, attributes: [.posixPermissions: 0o600])
        }
        try await launch(machine, runtime: runtime)
        return try await reach(machine.agentSocket, in: folder, within: Self.agentWait)
    }

    public func awaitInstallation(in folder: URL) async throws -> WindowsAgent {
        // A base this ncomputerd is not making, left by one that stopped while it made it, has nobody going through its
        // setup: it is turned off rather than left holding its memory and one of the Macs the licence allows.
        if making == nil, let pid = Self.running(reimsFolder.appendingPathComponent("data/reims-ctl/vms/base/qemu.pid")) {
            kill(pid, SIGKILL)
        }
        return try await reach(folder.appendingPathComponent("run/agent.sock"), in: folder, within: Self.agentWait)
    }

    public func start(_ computer: Computer, in folder: URL) async throws -> WindowsAgent {
        guard let runtime else { throw ComputerError(unavailable() ?? "macOS cannot run here.") }
        let machine = try machine(for: computer, in: folder)
        try await launch(machine, runtime: runtime)
        return try await reach(machine.agentSocket, in: folder, within: Self.agentWait)
    }

    public func connect(in folder: URL) async throws -> WindowsAgent {
        try await reach(folder.appendingPathComponent("run/agent.sock"), in: folder, within: Self.agentWait)
    }

    public func isRunning(in folder: URL) -> Bool {
        Self.running(folder.appendingPathComponent("run/qemu.pid")) != nil
    }

    /// Asks macOS to shut down through the agent, which macOS's apps cannot refuse; else as the power button's
    /// chord does, which they can; and turns the machine off if neither finishes in time.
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

    /// A Mac's disk is its base's size.
    /// TODO: Growing it would mean growing the thin disk and then macOS's container in it, with diskutil through the
    /// agent, as Windows' takes the space when it next starts.
    public func growDisk(in folder: URL, to gibibytes: Int) async throws {
        throw ComputerError("This computer’s disk capacity cannot change.")
    }

    /// TODO: The agent in macOS is never updated, so this is nil. macOS lets it on the local network for its signature,
    /// and the agent is signed for itself alone, so a new one would be asked about again, with nobody at the screen to
    /// allow it, and could not reach ncomputerd. Sign the agent with a Developer ID, then put a newer one in place as
    /// Windows' is, in a folder its account may write; until then a newer agent comes with a new base.
    public var agentVersion: String? { nil }

    public func updateAgent(_ agent: WindowsAgent) async throws {
        throw ComputerError("Noodle's agent in macOS comes with its base and is not updated in place.")
    }

    // MARK: Running

    /// The computer's machine, over the base it was made from.
    private func machine(for computer: Computer, in folder: URL) throws -> MacOSMachine {
        let name = (try? String(contentsOf: folder.appendingPathComponent("base"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = name.map { MacOSBase(folder: macOS.appendingPathComponent($0, isDirectory: true)) }
        guard let base, let identity = base.identity else {
            throw ComputerError("The macOS this computer was made from is gone. Delete the computer and make it again.")
        }
        var machine = MacOSMachine(folder: folder, id: computer.id, base: base, identity: identity, cpus: computer.cpuCount, memoryGiB: computer.memoryGiB)
        machine.network = computer.networkEnabled
        return machine
    }

    private func launch(_ machine: MacOSMachine, runtime: MacOSRuntime) async throws {
        guard !isRunning(in: machine.folder) else { throw ComputerError("This computer is running already.") }
        guard let firmware = runtime.firmware else { throw ComputerError(unavailable() ?? "macOS cannot run here.") }
        guard Self.runningMacs() < Self.licensed else { throw ComputerError(Self.atLimit) }
        try FileManager.default.createDirectory(at: machine.run, withIntermediateDirectories: true)
        for stale in [machine.monitor, machine.agentSocket] { try? FileManager.default.removeItem(at: stale) }
        try await QEMUWindows.startInBackground("env", MacOSMachine.environment + [runtime.qemu.path] + machine.arguments(firmware: firmware),
                                                log: machine.run.appendingPathComponent("qemu.log"))
    }

    /// Connects to the agent's socket and waits until the agent says hello, asking it to every few seconds. The agent
    /// connects again by itself whenever its connection ends, as when macOS restarts.
    private func reach(_ socket: URL, in folder: URL, within limit: Duration) async throws -> WindowsAgent {
        try await reach(socket, while: { [weak self] in self?.isRunning(in: folder) == true }, within: limit)
    }

    private func reach(_ socket: URL, while running: () -> Bool, within limit: Duration) async throws -> WindowsAgent {
        let deadline = ContinuousClock.now + limit
        var agent: WindowsAgent?
        while ContinuousClock.now < deadline {
            guard running() else { throw ComputerError("macOS stopped.") }
            if agent == nil, let fd = QEMUWindows.connectSocket(socket) {
                agent = WindowsAgent(host: FileHandle(fileDescriptor: fd, closeOnDealloc: true))
            }
            if let agent {
                if agent.hello != nil { return agent }
                agent.ping()
            }
            try await Task.sleep(for: .seconds(2))
        }
        throw ComputerError("macOS is running, but Noodle's agent in it did not answer. If it only just started, try again in a minute; otherwise stop the computer and start it again.")
    }

    /// Shuts down the macOS that `pid` runs through `agent`, its agent's one connection, when it answers.
    private func shutDown(_ pid: Int32, agent: WindowsAgent?, monitor: URL) async {
        if let agent {
            // The answer may not come before macOS goes, so it is not waited for.
            Task { _ = try? await agent.call(20) }
            let gone = await Self.ends(pid, within: Self.shutdownWait)
            agent.disconnected("macOS shut down.")
            if gone { return }
        }
        // TODO: macOS shows no dialog for the chord, but an app can still hold its shutdown up, as Terminal does with
        // a command running; with an agent that answers it is not needed.
        try? await QEMUMonitor.execute(monitor, JSONSerialization.data(withJSONObject: [
            "execute": "send-key", "arguments": ["keys": ["ctrl", "alt", "meta_l", "power"].map { ["type": "qcode", "data": $0] }],
        ]))
        if await Self.ends(pid, within: .seconds(30)) { return }
        try? await QEMUMonitor.send(monitor, "quit")
        try? await Task.sleep(for: .seconds(2))
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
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

    /// How many macOS virtual machines run on this machine, ncomputerd's and anyone else's, as Apple's licence counts.
    nonisolated static func runningMacs(proc: URL = URL(fileURLWithPath: "/proc")) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: proc.path)) ?? []).filter { entry in
            guard Int(entry) != nil, let line = try? Data(contentsOf: proc.appendingPathComponent("\(entry)/cmdline")) else { return false }
            let words = line.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
            return words.first?.hasSuffix("qemu-system-aarch64") == true && words.contains { $0.hasPrefix("vmapple") }
        }.count
    }

    // MARK: The base

    /// Makes the base unless a current one is there; a second computer made meanwhile waits for the same one.
    private var making: Task<Void, Error>?
    private func ensure(_ base: MacOSBase, runtime: MacOSRuntime, guest: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        if base.isCurrent { return }
        if let making { return try await making.value }
        let task = Task { try await self.make(base, runtime: runtime, guest: guest, progress: progress) }
        making = task
        defer { making = nil }
        try await task.value
    }

    /// Where reims-ctl keeps its settings, downloads and machines while it makes the base: a folder of ncomputerd's,
    /// so nothing of the account's own reims-ctl is touched, with the runtime's QEMU and firmware as its install.
    private struct Reims {
        let folder: URL
        let runtime: MacOSRuntime
        var machine: URL { folder.appendingPathComponent("data/reims-ctl/vms/base", isDirectory: true) }

        var environment: [String: String] {
            var environment = ProcessInfo.processInfo.environment
            for (key, path) in [("XDG_DATA_HOME", "data"), ("XDG_CONFIG_HOME", "config"), ("XDG_CACHE_HOME", "cache"), ("XDG_RUNTIME_DIR", "run")] {
                environment[key] = folder.appendingPathComponent(path).path
            }
            return environment
        }

        func make() throws {
            let files = FileManager.default
            try? files.removeItem(at: folder)
            let install = folder.appendingPathComponent("data/reims-ctl", isDirectory: true)
            try files.createDirectory(at: install.appendingPathComponent("qemu"), withIntermediateDirectories: true)
            for path in ["config", "cache"] { try files.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true) }
            try files.createDirectory(at: folder.appendingPathComponent("run"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try files.createSymbolicLink(at: install.appendingPathComponent("qemu/current"), withDestinationURL: runtime.folder)
            try files.createSymbolicLink(at: install.appendingPathComponent("ambrosia"), withDestinationURL: runtime.firmwareFolder)
        }

        /// Runs reims-ctl to its end, returning what it said.
        @discardableResult func run(_ arguments: [String]) async throws -> String {
            let (program, environment) = (runtime.reimsCtl, self.environment)
            return try await Task.detached {
                let process = Process()
                process.executableURL = program
                process.arguments = arguments
                process.environment = environment
                let output = Pipe()
                process.standardOutput = output
                process.standardError = output
                process.standardInput = FileHandle.nullDevice
                try process.run()
                let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    throw ComputerError("reims-ctl \(arguments.first ?? "") failed: \(String(said.trimmingCharacters(in: .whitespacesAndNewlines).suffix(500)))")
                }
                return said
            }.value
        }

        /// Starts reims-ctl, which runs on by itself, what it says going to `log`.
        func start(_ arguments: [String], log: URL) throws -> Process {
            let process = Process()
            process.executableURL = runtime.reimsCtl
            process.arguments = arguments
            process.environment = environment
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let handle = try FileHandle(forWritingTo: log)
            process.standardOutput = handle
            process.standardError = handle
            process.standardInput = FileHandle.nullDevice
            try process.run()
            return process
        }
    }

    private func make(_ base: MacOSBase, runtime: MacOSRuntime, guest: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        let installer = try await download(progress: progress)
        let reims = Reims(folder: reimsFolder, runtime: runtime)
        let making = macOS.appendingPathComponent("making", isDirectory: true)
        // One left making the base when ncomputerd stopped is turned off: this one starts again.
        if let pid = Self.running(reims.machine.appendingPathComponent("qemu.pid")) { kill(pid, SIGKILL) }
        guard Self.runningMacs() < Self.licensed else { throw ComputerError(Self.atLimit) }
        try reims.make()
        try? FileManager.default.removeItem(at: making)
        try FileManager.default.createDirectory(at: making, withIntermediateDirectories: true)

        progress("Restoring macOS")
        try await reims.run(["create", "base", "--ipsw", installer.path, "--disk-size", "\(MacOSBase.diskGiB)G", "--cpus", "4", "--memory", "6G"])
        try await reims.run(["set", "base", "--audio", "false"])

        // The agent and its setup, with the account's password, which setup.sh deletes once it signs in by itself.
        let password = QEMUWindows.password()
        let files = making.appendingPathComponent("setup", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        for name in MacOSGuestFiles.names { try FileManager.default.copyItem(at: guest.appendingPathComponent(name), to: files.appendingPathComponent(name)) }
        FileManager.default.createFile(atPath: files.appendingPathComponent("password").path, contents: Data(password.utf8), attributes: [.posixPermissions: 0o600])
        try await QEMUWindows.run("tar", ["-cf", making.appendingPathComponent("setup.tar").path, "-C", files.path, "."])
        try FileManager.default.removeItem(at: files)

        progress("Starting macOS for the first time")
        let extras = MacOSBase.firstStartArguments(in: making).map { "'\($0)'" }.joined(separator: " ")
        let starting = try reims.start(["start", "base", "--headless", "--extra-args", extras], log: making.appendingPathComponent("start.log"))
        let pidFile = reims.machine.appendingPathComponent("qemu.pid")
        do {
            // reims-ctl finishes the machine once macOS's first start resets it, and starts it again; it says so by
            // removing what it kept for the first start.
            let deadline = ContinuousClock.now + .seconds(30 * 60)
            while true {
                let firstLeft = FileManager.default.fileExists(atPath: reims.machine.appendingPathComponent("isc.pre-eacs").path)
                let running = Self.running(pidFile) != nil
                if !firstLeft, running { break }
                if !starting.isRunning, starting.terminationStatus != 0 || firstLeft || !running {
                    let said = (try? String(contentsOf: making.appendingPathComponent("start.log"), encoding: .utf8)) ?? ""
                    throw ComputerError("macOS's first start failed: \(String(said.trimmingCharacters(in: .whitespacesAndNewlines).suffix(500)))")
                }
                guard ContinuousClock.now < deadline else { throw ComputerError("macOS's first start did not finish in 30 minutes.") }
                try await Task.sleep(for: .seconds(3))
            }
            let monitor = reims.machine.appendingPathComponent("qmp.sock")
            do {
                try await MacOSSetup(steps: MacOSSetup.steps).run(on: QEMUScreen(monitor: monitor, dump: making.appendingPathComponent("screen.ppm")),
                                                                  password: password, command: MacOSBase.setupCommand, progress: progress)
            } catch {
                // What the screen showed instead, for whoever looks into it.
                let shot = macOS.appendingPathComponent("setup-failed.ppm")
                try? await QEMUMonitor.send(monitor, "screendump", ["filename": shot.path, "format": "ppm"])
                print("ncomputerd: macOS's setup stopped; its screen then is in \(shot.path)")
                throw error
            }
            progress("Finishing macOS")
            let agent = try await reach(making.appendingPathComponent("agent.sock"), while: { Self.running(pidFile) != nil }, within: .seconds(5 * 60))
            guard let pid = Self.running(pidFile) else { throw ComputerError("macOS stopped before it was set up.") }
            await shutDown(pid, agent: agent, monitor: monitor)
            for _ in 0..<30 where starting.isRunning { try await Task.sleep(for: .seconds(1)) }
            if starting.isRunning { starting.terminate() }
        } catch {
            if let pid = Self.running(pidFile) { kill(pid, SIGKILL) }
            if starting.isRunning { starting.terminate() }
            throw error
        }

        // The base: the machine's disks and settled bundle, and its identity, which the bundle was made for.
        let command = making.appendingPathComponent("command.sh")
        try await reims.run(["command", "base", "-o", command.path])
        guard let bundle = MacOSBase.bundle(in: (try? String(contentsOf: command, encoding: .utf8)) ?? ""),
              let identity = MacOSBase.Identity(record: (try? String(contentsOf: reims.machine.appendingPathComponent("vm.toml"), encoding: .utf8)) ?? "") else {
            throw ComputerError("reims-ctl did not say how to start the macOS it made.")
        }
        try? FileManager.default.removeItem(at: base.folder)
        try FileManager.default.createDirectory(at: base.folder, withIntermediateDirectories: true)
        let trimmed = reims.machine.appendingPathComponent("aux.img.trimmed")
        try FileManager.default.moveItem(at: reims.machine.appendingPathComponent("disk.img"), to: base.disk)
        try FileManager.default.moveItem(at: FileManager.default.fileExists(atPath: trimmed.path) ? trimmed : reims.machine.appendingPathComponent("aux.img"), to: base.aux)
        try FileManager.default.copyItem(at: bundle, to: base.config)
        try base.finish(identity: identity, password: password)
        try? FileManager.default.removeItem(at: reims.folder)
        try? FileManager.default.removeItem(at: making)
    }

    /// Apple's restore image of the pinned release, in `Downloads`, downloaded and checked there now if it is not.
    private func download(progress: @escaping @MainActor (String) -> Void) async throws -> URL {
        let downloads = data.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let installer = downloads.appendingPathComponent(MacOSRelease.installer.lastPathComponent)
        if QEMUWindows.usable(installer) { return installer }
        let partial = installer.appendingPathExtension("part")
        try await QEMUWindows.download(MacOSRelease.installer, to: partial, size: MacOSRelease.size) { percent in progress("Downloading macOS \(ProgressText.count(percent, of: 100))%") }
        progress("Checking the macOS download")
        let sum = String(decoding: try await QEMUWindows.output("sha1sum", [partial.path]), as: UTF8.self).prefix(40)
        guard sum == MacOSRelease.sha1 else {
            try? FileManager.default.removeItem(at: partial)
            throw ComputerError("The macOS download did not match Apple's checksum.")
        }
        try FileManager.default.moveItem(at: partial, to: installer)
        return installer
    }
}
