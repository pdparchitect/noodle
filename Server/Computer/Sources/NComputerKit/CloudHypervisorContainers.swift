// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CNComputer
import ComputerBridge
import ComputerContainers
import ComputerCore
import ComputerService
import Containerization
import ContainerizationExtras
import ContainerizationNetlink
import ContainerizationOCI
import Crypto
import Foundation
import Glibc

/// What running Linux computers takes on this machine: the Mac's kernel and Cloud Hypervisor.
enum ContainerTools {
    /// The kernel Noodle Computer's Linux computers boot on the Mac, which these boot too.
    static let pinnedKernel = "08c33f0a0580e92a7ed08e4d40d593a7dd4ca738ee5906b06f329d973d37e616"
    static let kernelName = "vmlinux-arm64"

    /// The pinned kernel: beside ncomputerd once installed, in its data folder, or in the checkout it was built from.
    static func kernel(beside program: URL, data: URL, checksum: String = pinnedKernel) -> URL? {
        let folder = program.deletingLastPathComponent()
        var candidates = [folder.appendingPathComponent(kernelName), folder.appendingPathComponent("../share/ncomputerd/\(kernelName)"),
                          data.appendingPathComponent("Runtime/\(kernelName)")]
        var parent = folder
        for _ in 0..<6 {
            candidates.append(parent.appendingPathComponent("Computer/Resources/Runtime/\(kernelName)"))
            parent = parent.deletingLastPathComponent()
        }
        return candidates.first { candidate in
            // Git LFS leaves a small pointer where it has not fetched the kernel.
            guard let size = (try? FileManager.default.attributesOfItem(atPath: candidate.path))?[.size] as? Int, size > 1_000_000 else { return false }
            return sha256Hex(of: candidate) == checksum
        }
    }

    static func sha256Hex(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What Noodle Server Computer brings to run computers on, QEMU, swtpm, Cloud Hypervisor and the firmware, in
    /// `runtime` beside ncomputerd (Server/Computer/Runtime).
    static func runtime(beside program: URL) -> URL {
        program.deletingLastPathComponent().appendingPathComponent("runtime", isDirectory: true)
    }

    /// Cloud Hypervisor: the one ncomputerd brings, beside ncomputerd, in its data folder, or installed.
    static func hypervisor(beside program: URL, data: URL) -> URL? {
        let folder = program.deletingLastPathComponent()
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/usr/bin").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        let candidates = [runtime(beside: program).appendingPathComponent("bin"), folder, folder.appendingPathComponent("../share/ncomputerd"),
                          data.appendingPathComponent("Runtime")] + path
        return candidates.map { $0.appendingPathComponent("cloud-hypervisor") }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The running ncomputerd.
    static var program: URL {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")).map(URL.init(fileURLWithPath:))
            ?? URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath()
    }
}

/// The network Linux computers share: a bridge on this machine, with NAT to its own network, and each running
/// computer's TAP device on it.
// TODO: Use LinuxBridgedNetwork for TAPs and addresses once its TAPDevice lets Cloud Hypervisor attach (#398).
enum ContainerNetwork {
    static let bridge = "ncomputer0"
    static let subnet = "10.213.64.0/24"
    static let gateway = try! IPv4Address("10.213.64.1")

    /// The addresses running computers have on the bridge, behind the bridge's own.
    struct Leases {
        private var taken: [String: UInt32] = [:]

        mutating func take(_ id: String) throws -> CIDRv4 {
            let base = gateway.value & 0xFFFF_FF00
            guard let host = (2...254).map(UInt32.init).first(where: { !taken.values.contains($0) }) else {
                throw ComputerBridgeError("This machine runs as many Linux computers as their network has room for.")
            }
            taken[id] = host
            return try CIDRv4("\(IPv4Address(base | host))/24")
        }

        mutating func release(_ id: String) { taken[id] = nil }
    }

    /// The TAP device of the run `id`: within Linux's 15 bytes, and with a prefix ncomputerd knows as its own.
    static func tapName(for id: String) -> String {
        "nct" + String(id.lowercased().filter(\.isHexDigit).prefix(11))
    }

    static func isOwnTAP(_ name: String) -> Bool { name.hasPrefix("nct") && name.count == 14 }

    /// Makes the persistent TAP `name` on the bridge: Cloud Hypervisor opens it by name.
    static func makeTAP(_ name: String) throws {
        let result = ncomputer_tap_create(name)
        guard result == 0 else { throw ComputerBridgeError("ncomputerd could not make a network device: \(String(cString: strerror(-result)))") }
        do {
            let session = NetlinkSession(socket: try DefaultNetlinkSocket())
            try session.linkSetAttributes(interface: name, macAddress: nil, master: bridge)
            try session.linkSet(interface: name, up: true, mtu: 1500)
        } catch {
            removeTAP(name)
            throw ComputerBridgeError("ncomputerd could not connect a network device: \(error)")
        }
    }

    static func removeTAP(_ name: String) { _ = ncomputer_tap_delete(name) }

    /// TAP devices of computers that ran when ncomputerd last stopped.
    static func removeLeftoverTAPs() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/sys/class/net")) ?? [] where isOwnTAP(name) { removeTAP(name) }
    }

    /// The resolvers a computer can reach, from the first of these resolv.conf files that names any: not this
    /// machine's loopback, as systemd-resolved's stub, and IPv4 only, as computers have no IPv6 route.
    static func nameservers(from files: [String]) -> [String] {
        for text in files {
            let servers = text.split(separator: "\n").compactMap { line -> String? in
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count >= 2, fields[0] == "nameserver" else { return nil }
                let address = String(fields[1])
                guard (try? IPv4Address(address)) != nil, !address.hasPrefix("127.") else { return nil }
                return address
            }
            if !servers.isEmpty { return servers }
        }
        return []
    }

    static var machineNameservers: [String] {
        nameservers(from: ["/run/systemd/resolve/resolv.conf", "/etc/resolv.conf"].compactMap { try? String(contentsOfFile: $0, encoding: .utf8) })
    }
}

/// A Desktop under Cloud Hypervisor, which gives a machine no GPU: its X server draws into memory instead, set up
/// through the image's own hook for its server's configuration. People and bots see and use it through the image's
/// desktop surface over vsock, as on the Mac, which sends input through XTest, so it needs no input devices either.
enum ContainerDesktop {
    static let configurationPath = "/etc/desktop/xorg.conf"

    static let xorgConfiguration = """
        Section "ServerFlags"
            Option "AutoAddDevices" "false"
            Option "AutoEnableDevices" "false"
        EndSection
        Section "Device"
            Identifier "memory"
            Driver "dummy"
            VideoRam 65536
        EndSection
        Section "Monitor"
            Identifier "monitor"
            HorizSync 5.0-1000.0
            VertRefresh 5.0-200.0
            Modeline "1920x1080" 173.00 1920 2048 2248 2576 1080 1083 1088 1120 -hsync +vsync
            Modeline "1440x900" 106.50 1440 1528 1672 1904 900 903 909 934 -hsync +vsync
            Modeline "1280x800" 83.50 1280 1352 1480 1680 800 803 809 831 -hsync +vsync
        EndSection
        Section "Screen"
            Identifier "screen"
            Device "memory"
            Monitor "monitor"
            DefaultDepth 24
            SubSection "Display"
                Depth 24
                Modes "1920x1080" "1440x900" "1280x800"
            EndSubSection
        EndSection
        Section "ServerLayout"
            Identifier "layout"
            Screen "screen"
        EndSection

        """
}

/// Runs Linux computers as Noodle Computer does on the Mac, each its own small virtual machine from the same images
/// and disks, here under Cloud Hypervisor and KVM through the same Containerization.
@MainActor public final class CloudHypervisorContainers: ContainerHost {
    let data: URL
    /// Where Cloud Hypervisor keeps each running computer's sockets; short, as socket paths are.
    let runtime: URL
    let networking: Bool
    private var cache: URL { data.appendingPathComponent("Cache", isDirectory: true) }
    private lazy var kernel = ContainerTools.kernel(beside: ContainerTools.program, data: data)
    private var bridgeReady = false
    private var leases = ContainerNetwork.Leases()
    /// Computers stopping now, which start again only once stopped.
    private var stopping: [UUID: Task<Void, Never>] = [:]

    /// `networking` is whether this process holds what giving computers a network takes.
    public init(data: URL, runtime: URL, networking: Bool) {
        self.data = data
        self.runtime = runtime
        self.networking = networking
        Self.endLeftovers(in: runtime)
        if networking { ContainerNetwork.removeLeftoverTAPs() }
    }

    /// Computers that ran when ncomputerd last stopped: their connection to it is gone, so they cannot be used.
    static func endLeftovers(in runtime: URL) {
        let marker = "--api-socket"
        var ended: [Int32] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? [] {
            guard let pid = Int32(name), let line = try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(name)/cmdline")) else { continue }
            let arguments = line.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
            guard arguments.first?.hasSuffix("cloud-hypervisor") == true,
                  let index = arguments.firstIndex(of: marker), index + 1 < arguments.count,
                  arguments[index + 1].hasPrefix(runtime.path + "/") else { continue }
            kill(pid, SIGKILL)
            ended.append(pid)
        }
        // Their network devices are free only once they are gone.
        for pid in ended {
            for _ in 0..<100 where FileManager.default.fileExists(atPath: "/proc/\(pid)/cmdline") && !isZombie(pid) { usleep(20_000) }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: runtime.path)) ?? [] {
            try? FileManager.default.removeItem(at: runtime.appendingPathComponent(name))
        }
    }

    /// Whether `pid` has ended, waiting only for its parent to collect it.
    private static func isZombie(_ pid: Int32) -> Bool {
        guard let status = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let close = status.lastIndex(of: ")") else { return true }
        return status[status.index(after: close)...].trimmingCharacters(in: .whitespaces).hasPrefix("Z")
    }

    public func unavailable() -> String? {
        #if !arch(arm64)
        return "Linux computers need an Arm machine here for now."
        #else
        guard access("/dev/kvm", R_OK | W_OK) == 0 else {
            return "This machine cannot run Linux computers: ncomputerd cannot use KVM (/dev/kvm). Add its account to the kvm group."
        }
        guard kernel != nil else {
            return "This machine cannot run Linux computers: Noodle Computer's Linux kernel is missing. Put vmlinux-arm64 in \(data.appendingPathComponent("Runtime").path)."
        }
        guard ContainerTools.hypervisor(beside: ContainerTools.program, data: data) != nil else {
            return "This machine cannot run Linux computers: install Cloud Hypervisor (cloud-hypervisor)."
        }
        return nil
        #endif
    }

    /// Unpacked images' systems, which new and updated computers share.
    private var systems: SystemDisks { SystemDisks(folder: cache.appendingPathComponent("Systems", isDirectory: true)) }

    /// What preparing an image says, as text with how far it got.
    private static func reporting(_ progress: @escaping @MainActor (String) -> Void) -> @Sendable (String, TransferProgress?) async -> Void {
        { label, transfer in
            var text = label
            if let transfer, transfer.expected > 0 { text += " \(min(100, Int(transfer.received * 100 / transfer.expected)))%" }
            let said = text
            await MainActor.run { progress(said) }
        }
    }

    public func prepare(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        let state = try await ContainerImages.prepareImage(computer: computer, directory: folder, cache: cache, previous: nil,
                                                           systemDisks: systems, status: Self.reporting(progress))
        guard let state else { throw ComputerBridgeError("The computer image could not be prepared.") }
        try state.activate(in: folder)
    }

    public func isCurrent(_ computer: Computer, in folder: URL) async throws -> Bool {
        guard let current = try await ContainerImages.imageIsCurrent(computer: computer, directory: folder, cache: cache) else {
            throw ComputerError("The registry does not say whether this image is current.")
        }
        return current
    }

    public func growDisk(_ computer: Computer, in folder: URL, to gibibytes: Int) async throws {
        await stopping[computer.id]?.value
        let upper = try ContainerDiskState.load(in: folder).directory(in: folder).appendingPathComponent("Upper.ext4")
        try await Task.detached { try ContainerDisks.grow(upper, to: UInt64(gibibytes) * 1_073_741_824) }.value
    }

    public func updateImage(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws -> ImageUpdate {
        await stopping[computer.id]?.value
        guard let kernel, let hypervisor = ContainerTools.hypervisor(beside: ContainerTools.program, data: data) else {
            throw ComputerBridgeError(unavailable() ?? "This machine cannot run Linux computers.")
        }
        let previous = try ContainerDiskState.load(in: folder)
        guard let candidate = try await ContainerImages.prepareImage(computer: computer, directory: folder, cache: cache, previous: previous,
                                                                     systemDisks: systems, status: Self.reporting(progress)) else {
            return .alreadyCurrent
        }
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: candidate.directory(in: folder)) } }
        // As on the Mac: the new disks are taken only once a computer starts from them with its files in place. It
        // needs no network or desktop for that.
        progress("Checking that the updated computer starts…")
        let check = try await ContainerMachine.start(computer: computer, folder: folder, cache: cache, kernel: kernel, hypervisor: hypervisor,
                                                     runtime: runtime, interface: nil, resolvers: [], state: candidate, desktop: false)
        let works = await check.succeeds(ContainerImages.overlayCheckCommand)
        await check.closeAndWait()
        guard works else { throw ComputerBridgeError("The updated writable filesystem did not start correctly.") }
        try candidate.activate(in: folder)
        committed = true
        // One complete earlier pair of disks is kept, to go back to; never the one in use or the one just replaced.
        if let obsolete = previous.previousGeneration, obsolete != previous.generation, obsolete != candidate.generation {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("Layers").appendingPathComponent(obsolete.uuidString.lowercased()))
        }
        return ContainerImages.movesSystem(from: previous.directory(in: folder), to: candidate.directory(in: folder)) ? .movedSystem : .updated
    }

    public func start(_ computer: Computer, in folder: URL) async throws -> any ComputerRun {
        await stopping[computer.id]?.value
        guard let kernel, let hypervisor = ContainerTools.hypervisor(beside: ContainerTools.program, data: data) else {
            throw ComputerBridgeError(unavailable() ?? "This machine cannot run Linux computers.")
        }
        var interface: (any Interface)?
        let interfaceID = UUID().uuidString
        var resolvers: [String] = []
        if computer.networkEnabled {
            guard networking else {
                throw ComputerBridgeError("ncomputerd cannot give this computer a network: it needs CAP_NET_ADMIN and CAP_NET_RAW.")
            }
            resolvers = ContainerNetwork.machineNameservers
            guard !resolvers.isEmpty else { throw ComputerBridgeError("This machine has no DNS server a computer can reach.") }
            interface = try makeInterface(interfaceID)
        }
        let release: @MainActor () -> Void = { [weak self] in
            guard interface != nil else { return }
            ContainerNetwork.removeTAP(ContainerNetwork.tapName(for: interfaceID))
            self?.leases.release(interfaceID)
        }
        do {
            let machine = try await ContainerMachine.start(computer: computer, folder: folder, cache: cache, kernel: kernel,
                                                           hypervisor: hypervisor, runtime: runtime, interface: interface,
                                                           resolvers: resolvers)
            let id = computer.id
            machine.onStop = { [weak self] task in
                self?.stopping[id] = Task {
                    await task.value
                    release()
                    self?.stopping[id] = nil
                }
            }
            return machine
        } catch {
            release()
            throw error
        }
    }

    /// A TAP device on the computers' bridge with an address of its own, making the bridge and its NAT the first time.
    private func makeInterface(_ id: String) throws -> any Interface {
        if !bridgeReady {
            do {
                try BridgeManager(name: ContainerNetwork.bridge, subnet: try CIDRv4(ContainerNetwork.subnet), enableNAT: true).create()
            } catch {
                throw ComputerBridgeError("ncomputerd could not make the computers' network: \(error)")
            }
            bridgeReady = true
        }
        let address = try leases.take(id)
        let name = ContainerNetwork.tapName(for: id)
        do { try ContainerNetwork.makeTAP(name) } catch {
            leases.release(id)
            throw error
        }
        return TAPInterface(tapName: name, ipv4Address: address, ipv4Gateway: ContainerNetwork.gateway)
    }
}

/// A Linux computer while it runs: its virtual machine, the workspace container in it, and clients' shells and files.
@MainActor final class ContainerMachine: ComputerRun {
    private var knownHome: String?
    /// The computer's user's home, as its own shell has it.
    func home() async throws -> String {
        if let knownHome { return knownHome }
        let output = ComputerOutput()
        let result = try await run(#"printf '%s' "$HOME""#, [], output: output, timeout: 10)
        let home = output.text()
        guard result.code == 0, home.hasPrefix("/") else { throw ComputerBridgeError("The computer did not say where its home is.") }
        knownHome = home
        return home
    }
    private let pod: LinuxPod
    private let guest: LinuxProcessConfiguration
    var onEnd: (() -> Void)?
    /// Told of its stop, which finishes on its own.
    var onStop: ((Task<Void, Never>) -> Void)?
    private var stopped = false
    private var watch: Task<Void, Never>?
    /// A Desktop's supervisor, the image's /init.
    private var desktop: LinuxProcess?
    /// A Desktop's screen, through the image's desktop-surface helper on its vsock port, as on the Mac.
    private(set) var surface: DesktopSurfaceConnection?

    private init(pod: LinuxPod, guest: LinuxProcessConfiguration) {
        self.pod = pod
        self.guest = guest
    }

    /// Starts the computer whose disks are in `folder`, as Noodle Computer starts one on the Mac. Its network is
    /// `interface`, an address on the computers' bridge, and `resolvers`; none without. `state` is the disks it
    /// starts from, when not those in use, as an updated image's while they are checked; `desktop` is whether a
    /// Desktop's desktop starts too.
    static func start(computer: Computer, folder: URL, cache: URL, kernel: URL, hypervisor: URL, runtime: URL,
                      interface: (any Interface)?, resolvers: [String], state: ContainerDiskState? = nil,
                      desktop: Bool = true) async throws -> ContainerMachine {
        let state = try state ?? ContainerDiskState.load(in: folder)
        let layers = state.directory(in: folder)
        let image = try JSONDecoder().decode(ContainerizationOCI.Image.self, from: Data(contentsOf: layers.appendingPathComponent("ImageConfig.json")))
        let guest = image.config.map { LinuxProcessConfiguration(from: $0) } ?? LinuxProcessConfiguration()
        if computer.hasDesktop { try ContainerImages.requireNativeDesktop(labels: image.config?.labels) }
        let manager = try CHVirtualMachineManager(
            kernel: Kernel(path: kernel, platform: .linuxArm),
            initialFilesystem: .block(format: "ext4", source: ContainerImages.initDisk(in: cache).path, destination: "/", options: ["ro"]),
            chBinary: hypervisor, runtimeRoot: runtime)
        let hostname = ContainerRegistry.bundled.hostname
        let pod = try LinuxPod("computer-" + computer.id.uuidString.lowercased(), vmm: manager) { config in
            config.cpus = computer.cpuCount
            config.memoryInBytes = UInt64(computer.memoryGiB) * 1_073_741_824
            config.hostname = hostname
            config.hosts = ContainerImages.hosts(for: hostname)
            config.volumes = [
                .init(name: "noodle-base", source: .diskImage(path: layers.appendingPathComponent("Base.ext4"), readOnly: true), format: "ext4"),
                .init(name: "noodle-upper", source: .diskImage(path: layers.appendingPathComponent("Upper.ext4")), format: "ext4"),
            ]
            config.bootLog = .file(path: folder.appendingPathComponent("Boot.log"))
            if let interface {
                config.interfaces = [interface]
                config.dns = DNS(nameservers: [])
            }
        }
        let output = ComputerOutput()
        try await pod.addContainer("workspace", rootfs: .block(format: "ext4", source: layers.appendingPathComponent("Mount.ext4").path, destination: "/")) { config in
            config.memoryInBytes = UInt64(computer.memoryGiB) * 1_073_741_824
            config.process.arguments = ["/bin/sh", "-c", "mkdir -p /workspace; trap 'exit 0' TERM INT; while :; do sleep 1; done"]
            config.process.environmentVariables = ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/root", "TERM=dumb"]
            config.process.capabilities = ContainerImages.workspaceCapabilities
            config.process.stdout = output
            config.process.stderr = output
        }
        let machine = ContainerMachine(pod: pod, guest: guest)
        do {
            try await pod.create()
            try await ContainerImages.mountOverlay(in: pod, hosts: ContainerImages.hosts(for: hostname))
            try await pod.startContainer("workspace")
            if interface != nil {
                let process = try await pod.execInContainer("workspace", processID: "dns-setup") { config in
                    // The resolvers are passed as arguments, never interpolated as shell code.
                    config.arguments = ["/bin/sh", "-c", "printf 'nameserver %s\\n' \"$@\" > /etc/resolv.conf", "noodle-dns"] + resolvers
                    config.stdout = output
                    config.stderr = output
                }
                try await process.start()
                let status = try await process.wait(timeoutInSeconds: 10)
                try await process.delete()
                guard status.exitCode == 0 else { throw ComputerBridgeError("Could not configure the computer's DNS.") }
            }
            if computer.hasDesktop && desktop {
                machine.desktop = try await launchDesktop(in: pod, guest: guest)
                machine.surface = DesktopSurfaceConnection { try await pod.withVirtualMachineInstance { try await $0.dial(DesktopSurfaceConnection.port) } }
            }
        } catch {
            try? await pod.stop()
            throw ComputerBridgeError("The computer did not start: \(error.localizedDescription)\n\(output.text())")
        }
        // A machine that ends by itself, as when it ran out of memory, is not running any more.
        machine.watch = Task { [weak machine] in
            _ = try? await pod.waitContainer("workspace")
            guard let machine, !machine.stopped else { return }
            machine.onEnd?()
        }
        return machine
    }

    /// Starts a Desktop's supervisor, as root as on the Mac, once its X server is told to draw into memory; returns
    /// once the desktop says it is ready.
    private static func launchDesktop(in pod: LinuxPod, guest: LinuxProcessConfiguration) async throws -> LinuxProcess {
        let output = ComputerOutput()
        let configure = try await pod.execInContainer("workspace", processID: "desktop-configuration") { config in
            config.arguments = ["/bin/sh", "-c", "mkdir -p \"${2%/*}\" && printf '%s' \"$1\" > \"$2\"", "noodle-desktop",
                                ContainerDesktop.xorgConfiguration, ContainerDesktop.configurationPath]
            config.stdout = output
            config.stderr = output
        }
        try await configure.start()
        let configured = try await configure.wait(timeoutInSeconds: 10)
        try await configure.delete()
        guard configured.exitCode == 0 else { throw ComputerBridgeError("Could not set up the desktop's display.\n\(output.text())") }
        let process = try await pod.execInContainer("workspace", processID: "desktop") { config in
            config.arguments = ["/init"]
            config.environmentVariables = guest.environmentVariables
            config.stdout = output
            config.stderr = output
        }
        try await process.start()
        for _ in 0..<60 {
            if output.text().contains("[desktop] ready") { return process }
            try await Task.sleep(for: .milliseconds(500))
        }
        try? await process.kill(.kill)
        try? await process.delete()
        throw ComputerBridgeError("The Linux desktop did not start.\n" + output.text())
    }

    func openShell() async throws -> any ComputerShell {
        let id = UUID(), io = GuestTerminalIO()
        let process = try await ContainerProcesses.terminal(in: pod, guest: guest, io: io, id: id)
        let pod = pod, guest = guest
        return ContainerShell(id: id, io: io, process: process, foreground: { await ContainerProcesses.runsCommand(in: pod, guest: guest, terminal: id) })
    }

    /// Runs `script` with `arguments` as the computer's user; returns its exit code and what it said on stderr.
    private func run(_ script: String, _ arguments: [String], input: (any ReaderStream)? = nil, output: any Writer = ComputerOutput(),
                     timeout: Int64) async throws -> (code: Int32, errors: String) {
        let errors = ComputerOutput()
        let process = try await ContainerProcesses.file(in: pod, guest: guest, arguments: ["/bin/sh", "-c", script, "noodle-files"] + arguments,
                                                        input: input, output: output, errors: errors)
        try await process.start()
        do {
            let status = try await process.wait(timeoutInSeconds: timeout)
            try? await process.delete()
            return (status.exitCode, errors.text().trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            try? await process.kill(.kill); try? await process.delete()
            throw error
        }
    }

    func upload(_ staging: URL, to path: String) async throws -> Int64 {
        let target = try GuestPaths.sftp(path, windows: false)
        let fd = try ComputerTransferFiles.openSource(staging)
        let size = try ComputerTransferFiles.size(fd)
        Glibc.close(fd)
        guard size <= ComputerTransferFiles.limit else { throw ComputerBridgeError("Files up to 8 GB move this way.") }
        // Never replaces what is there, and what did not all arrive is not left as if it were the whole file.
        let result = try await run("""
            if [ -e "$1" ] || [ -L "$1" ]; then exit 17; fi
            set -C
            cat > "$1" || { rm -f -- "$1"; exit 1; }
            [ "$(stat -c %s -- "$1")" = "$2" ] || { rm -f -- "$1"; exit 18; }
            """, [target, String(size)], input: StagedFile(url: staging), timeout: 3600)
        switch result.code {
        case 0: return size
        case 17: throw ComputerBridgeError("An item with that name already exists.")
        case 18: throw ComputerBridgeError("The file changed or the transfer was incomplete.")
        default: throw ComputerBridgeError(result.errors.isEmpty ? "The file could not be put there." : result.errors)
        }
    }

    func download(_ path: String, to staging: URL) async throws -> Int64 {
        let target = try GuestPaths.sftp(path, windows: false)
        let size = ComputerOutput()
        let checked = try await run(#"[ -f "$1" ] && [ ! -L "$1" ] || exit 19; stat -c %s -- "$1""#, [target], output: size, timeout: 30)
        guard checked.code != 19 else { throw ComputerBridgeError("Only regular files can be downloaded.") }
        guard checked.code == 0, let expected = Int64(size.text().trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ComputerBridgeError(checked.errors.isEmpty ? "The file could not be read." : checked.errors)
        }
        guard expected <= ComputerTransferFiles.limit else { throw ComputerBridgeError("Files up to 8 GB move this way.") }
        let file = try StagingFile(url: staging)
        defer { file.finish() }
        let result = try await run(#"exec cat -- "$1""#, [target], output: file, timeout: 3600)
        guard result.code == 0, !file.failed else { throw ComputerBridgeError(file.failed ? "Cannot stage the download." : result.errors) }
        guard file.written == expected else { throw ComputerBridgeError("The file changed while it downloaded.") }
        return file.written
    }

    /// Noodle Computer's file helper, copied into the computer once a run, as the Mac does: where it was put.
    private var helper: Task<String, Error>?
    private func helperPath() async throws -> String {
        if let helper { return try await helper.value }
        let task = Task { () throws -> String in
            guard let url = LinuxGuestFiles.helper(beside: ContainerTools.program) else {
                throw ComputerBridgeError("ncomputerd's file helper is missing from linux-guest beside it: reinstall Noodle Server Computer.")
            }
            let output = ComputerOutput()
            let result = try await run(GuestFilesHelper.installScript, [UUID().uuidString.lowercased()], input: StagedFile(url: url),
                                       output: output, timeout: 15)
            let path = output.text().trimmingCharacters(in: .whitespacesAndNewlines)
            guard result.code == 0, GuestFilesHelper.isInstalled(at: path) else {
                throw ComputerBridgeError(result.errors.isEmpty ? "The computer did not take Noodle's file helper." : result.errors)
            }
            return path
        }
        helper = task
        do { return try await task.value } catch { helper = nil; throw error }
    }

    /// Runs the file helper with `arguments`; what it printed, which it fails beyond 16 MB rather than cut short.
    private func runHelper(_ arguments: [String]) async throws -> Data {
        let helper = try await helperPath()
        let output = HelperOutput()
        let result = try await run(#"helper="$1"; shift; exec "$helper" "$@""#, [helper] + arguments, output: output, timeout: 60)
        guard result.code == 0 else { throw ComputerBridgeError(result.errors.isEmpty ? "The computer's files could not be read." : result.errors) }
        guard let data = output.data else { throw ComputerBridgeError("The folder is too large to list.") }
        return data
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        let data = try await runHelper(["list", try GuestPaths.sftp(path, windows: false)])
        guard let files = try? JSONDecoder().decode([RemoteFile].self, from: data) else {
            throw ComputerBridgeError("The computer's file helper answered in a way ncomputerd cannot read.")
        }
        return files
    }

    func change(_ operation: String, path: String, destination: String?, version: String?) async throws {
        _ = try await runHelper(GuestFilesHelper.arguments(for: operation, path: try GuestPaths.sftp(path, windows: false),
                                                           destination: try destination.map { try GuestPaths.sftp($0, windows: false) },
                                                           version: version))
    }

    /// Whether `script` succeeds in the computer.
    func succeeds(_ script: String) async -> Bool { (try? await run(script, [], timeout: 30))?.code == 0 }

    /// Stops it, as `close` does, and returns once it has.
    func closeAndWait() async {
        var stopping: Task<Void, Never>?
        let told = onStop
        onStop = { stopping = $0; told?($0) }
        close()
        await stopping?.value
    }

    func close() {
        guard !stopped else { return }
        stopped = true
        watch?.cancel()
        let pod = pod, desktop = desktop, surface = surface
        let task = Task {
            await surface?.close()
            if let desktop {
                try? await desktop.kill(.term)
                if (try? await desktop.wait(timeoutInSeconds: 3)) == nil { try? await desktop.kill(.kill) }
                try? await desktop.delete()
            }
            try? await pod.killContainer("workspace", signal: .term)
            if (try? await pod.waitContainer("workspace", timeoutInSeconds: 5)) == nil {
                try? await pod.killContainer("workspace", signal: .kill)
            }
            // What the computer wrote reaches its disk before its machine goes.
            try? await pod.withVirtualMachineInstance { vm in
                let agent = try await vm.dialAgent()
                do { try await agent.sync(); try await agent.close() } catch { try? await agent.close(); throw error }
            }
            try? await pod.stop()
        }
        onStop?(task)
    }
}

/// Noodle Computer's file helper for Desktop and Shell computers, `linux-guest/noodle-files` beside ncomputerd, as its
/// release brings it, built from Computer/GuestFiles as the Mac's Noodle Computer builds it.
enum LinuxGuestFiles {
    static func helper(beside program: URL) -> URL? {
        let folder = program.deletingLastPathComponent()
        return [folder.appendingPathComponent("linux-guest/noodle-files"), folder.appendingPathComponent("../share/ncomputerd/linux-guest/noodle-files")]
            .first { FileManager.default.isReadableFile(atPath: $0.path) }
    }
}

/// What the file helper prints, kept whole up to 16 MB; nil once it said more.
private final class HelperOutput: Writer, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: Data? = Data()
    var data: Data? { lock.withLock { kept } }
    func write(_ data: Data) throws {
        lock.withLock {
            kept?.append(data)
            if (kept?.count ?? 0) > 16 << 20 { kept = nil }
        }
    }
    func close() throws {}
}

/// A client's staged file, read a piece at a time into the computer.
private final class StagedFile: ReaderStream, @unchecked Sendable {
    let url: URL
    init(url: URL) { self.url = url }
    func stream() -> AsyncStream<Data> {
        let url = url
        return AsyncStream { continuation in
            guard let handle = try? FileHandle(forReadingFrom: url) else { continuation.finish(); return }
            while let data = try? handle.read(upToCount: 1 << 16), !data.isEmpty { continuation.yield(data) }
            try? handle.close()
            continuation.finish()
        }
    }
}

/// The staging file a client waits on, written as the computer sends it.
private final class StagingFile: Writer, @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private(set) var written: Int64 = 0
    private(set) var failed = false

    init(url: URL) throws {
        fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ComputerBridgeError("Cannot stage the download.") }
    }

    func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard !failed else { return }
        let count = data.withUnsafeBytes { Glibc.write(fd, $0.baseAddress, data.count) }
        if count == data.count { written += Int64(count) } else { failed = true }
    }

    func close() throws {}
    func finish() { Glibc.close(fd) }
}
