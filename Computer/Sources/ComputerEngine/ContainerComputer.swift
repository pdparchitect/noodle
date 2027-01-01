// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Runtime architecture follows ChatBotKit Studio (Apache-2.0): embedded
// Containerization, vminit, journaled rootfs, and NAT with guest DHCP.
import ComputerBridge
import ComputerContainers
import ComputerCore
import ComputerService
import Containerization
import ContainerizationError
import ContainerizationEXT4
import ContainerizationExtras
import ContainerizationOCI
import Foundation
import Virtualization

public actor ContainerComputer {
    public init() {}
    private var pod: LinuxPod?
    private var commandProcess: LinuxProcess?
    private var desktopProcess: LinuxProcess?
    private var terminalProcess: LinuxProcess?
    private var terminalIO: GuestTerminalIO?
    private var terminalID: UUID?
    private var terminalMonitor: Task<Void, Never>?
    private var guestConfiguration = LinuxProcessConfiguration()
    private(set) var display: NativeDisplay?
    /// Waits for the computer to end by itself, until Stop.
    private var endWatch: Task<Void, Never>?
    /// Stops what is left of a computer that ended by itself.
    private var cleanUp: Task<Void, Never>?
    private let endReport = ContainerEndReport()

    static func prepare(computer: Computer, directory: URL, cache: URL,
                        status: @escaping @Sendable (String, TransferProgress?) async -> Void) async throws {
        guard let state = try await ContainerImages.prepareImage(computer: computer, directory: directory, cache: cache,
                                                                previous: nil, status: status) else {
            throw ComputerError("The computer image could not be prepared.")
        }
        try state.activate(in: directory)
    }

    /// `network` puts a computer behind a gateway instead of NAT; it gives itself the slot's address, so it needs no DHCP.
    /// Without `desktop`, a desktop's image starts without its desktop, as an image update's check does.
    public func start(computer: Computer, directory: URL, cache: URL, kernel: URL,
               preparedState: ContainerDiskState? = nil, network: ComputerNetwork = .nat, desktop: Bool = true,
               desktopWallpaper: URL? = nil) async throws -> String {
        var behindGateway: GatewayAttachment?
        if case .gateway(let attachment) = network { behindGateway = attachment }
        let usesNAT = computer.networkEnabled && behindGateway == nil
        guard pod == nil else { throw ComputerError("This computer is already running.") }
        try Self.requireSupportedImage(computer)
        let state = try preparedState ?? ContainerDiskState.load(in: directory)
        let layers = state.directory(in: directory)
        if usesNAT, !FileManager.default.fileExists(atPath: layers.appendingPathComponent("Network.ext4").path) {
            try await ContainerImages.prepareNetworkDisk(computer: computer, layers: layers,
                                              store: ImageStore(path: cache.appendingPathComponent("Images")))
        }
        let savedImage = try JSONDecoder().decode(ContainerizationOCI.Image.self,
            from: Data(contentsOf: layers.appendingPathComponent("ImageConfig.json")))
        guestConfiguration = savedImage.config.map { LinuxProcessConfiguration(from: $0) } ?? LinuxProcessConfiguration()
        let vmm = VZVirtualMachineManager(kernel: Kernel(path: kernel, platform: .linuxArm),
            initialFilesystem: .block(format: "ext4", source: ContainerImages.initDisk(in: cache).path,
                                      destination: "/", options: ["ro"]))
        let interface = try CIDRv4("192.0.2.2/24")
        var display: NativeDisplay?
        if computer.hasDesktop {
            try ContainerImages.requireNativeDesktop(labels: savedImage.config?.labels)
        }
        if computer.hasDesktop, desktop {
            display = NativeDisplay { [weak self] in
                guard let self else { throw ComputerError("The computer is not running.") }
                return try await self.dialDesktopSurface()
            }
        }
        let runtime = try LinuxPod("computer-" + computer.id.uuidString.lowercased(), vmm: vmm) { config in
            if let display { config.extensions.append(display) }
            config.cpus = computer.cpuCount
            config.memoryInBytes = UInt64(computer.memoryGiB) * 1_073_741_824
            config.hostname = ContainerRegistry.bundled.hostname
            config.hosts = ContainerImages.hosts(for: ContainerRegistry.bundled.hostname)
            config.volumes = [
                .init(name: "noodle-base", source: .diskImage(path: layers.appendingPathComponent("Base.ext4"), readOnly: true), format: "ext4"),
                .init(name: "noodle-upper", source: .diskImage(path: layers.appendingPathComponent("Upper.ext4")), format: "ext4")
            ]
            config.bootLog = .file(path: directory.appendingPathComponent("Boot.log"))
            if let behindGateway, computer.networkEnabled {
                config.interfaces = [behindGateway.interface]
                config.dns = DNS(nameservers: [])
            } else if computer.networkEnabled {
                config.interfaces = [NATInterface(ipv4Address: interface, ipv4Gateway: nil)]
                config.dns = DNS(nameservers: [])
            }
        }
        let output = ComputerOutput()
        if usesNAT {
            try await runtime.addContainer("network-init", rootfs: .block(format: "ext4",
                source: layers.appendingPathComponent("Network.ext4").path, destination: "/")) { config in
                config.process.arguments = ["/bin/sh", "-c", """
                    set -eu
                    ip link set eth0 up
                    attempts=0
                    while [ "$(cat /sys/class/net/eth0/carrier)" != 1 ]; do
                        attempts=$((attempts + 1))
                        if [ "$attempts" -ge 10 ]; then
                            echo 'NOODLE_NETWORK_NO_CARRIER'
                            exit 1
                        fi
                        sleep 1
                    done
                    ip address flush dev eth0
                    ip route flush dev eth0 || true
                    udhcpc -i eth0 -n -q -t 5 -T 2
                    cat /etc/resolv.conf
                    ip -4 -o addr show dev eth0 | awk '{split($4,a,"/"); print "NOODLE_IPV4=" a[1]}'
                    """]
                config.process.environmentVariables = ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"]
                config.process.stdout = output
                config.process.stderr = output
                var capabilities = config.process.capabilities
                capabilities.bounding.append(.netAdmin)
                capabilities.effective.append(.netAdmin)
                capabilities.permitted.append(.netAdmin)
                config.process.capabilities = capabilities
            }
        }
        try await runtime.addContainer("workspace", rootfs: .block(format: "ext4",
            source: layers.appendingPathComponent("Mount.ext4").path, destination: "/")) { config in
            config.memoryInBytes = UInt64(computer.memoryGiB) * 1_073_741_824
            config.process.arguments = ["/bin/sh", "-c", "mkdir -p /workspace; trap 'exit 0' TERM INT; while :; do sleep 1; done"]
            config.process.environmentVariables = ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/root", "TERM=dumb"]
            // Every process started in the workspace inherits these.
            config.process.capabilities = ContainerImages.workspaceCapabilities
            config.process.stdout = output
            config.process.stderr = output
        }
        // Retain ownership before resource acquisition, including failed creates.
        pod = runtime
        do {
            try await runtime.create()
            try await ContainerImages.mountOverlay(in: runtime, hosts: ContainerImages.hosts(for: ContainerRegistry.bundled.hostname))
            try Task.checkCancellation()
            if usesNAT {
                try await runtime.startContainer("network-init")
                let status = try await runtime.waitContainer("network-init", timeoutInSeconds: 30)
                if output.text().contains("NOODLE_NETWORK_NO_CARRIER") {
                    throw ComputerError("macOS could not connect this computer’s virtual network interface. Its NAT service may need recovery. Shut down other virtual machines and restart your Mac, then try again. Your computer’s disk is unchanged.")
                }
                guard status.exitCode == 0 else { throw ComputerError("The virtual network did not provide an address. Try starting again.\n\(output.text())") }
            }
            try await runtime.startContainer("workspace")
            if computer.networkEnabled {
                let resolvers = behindGateway.map { ["nameserver " + $0.nameserver] }
                    ?? output.text().split(separator: "\n").map(String.init).filter { $0.hasPrefix("nameserver ") }
                guard !resolvers.isEmpty else { throw ComputerError("DHCP returned no DNS servers.") }
                let process = try await runtime.execInContainer("workspace", processID: "dns-setup") { config in
                    // DHCP output is passed as arguments, never interpolated as shell code.
                    config.arguments = ["/bin/sh", "-c", "printf '%s\\n' \"$@\" > /etc/resolv.conf", "noodle-dns"] + resolvers
                    config.stdout = output
                    config.stderr = output
                }
                try await process.start()
                let status = try await process.wait(timeoutInSeconds: 10)
                try await process.delete()
                guard status.exitCode == 0 else { throw ComputerError("Could not configure workspace DNS.") }
            }
            if let display {
                if let desktopWallpaper { try await installWallpaper(desktopWallpaper, in: runtime) }
                try await launchDesktop(in: runtime)
                self.display = display
                return "Linux desktop is ready."
            }
            return "Alpine Linux is ready. Commands run inside this computer, not on your Mac.\nWorking directory: /workspace\n" + output.text()
        } catch {
            try? await stop()
            throw error
        }
    }

    /// Install the app's background into the guest's writable layer before the desktop starts.
    private func installWallpaper(_ wallpaper: URL, in runtime: LinuxPod) async throws {
        guard let size = try wallpaper.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw ComputerError("The desktop wallpaper is empty.")
        }
        let input = try FileInput(url: wallpaper, limit: Int64(size))
        let process = try await runtime.execInContainer("workspace", processID: "desktop-wallpaper") { config in
            config.arguments = ["/bin/sh", "-c", """
                set -eu
                target=/usr/share/backgrounds/desktop-wallpaper.png
                tmp=$(mktemp "$target.XXXXXX")
                trap 'rm -f "$tmp"' EXIT
                cat > "$tmp"
                test "$(wc -c < "$tmp")" -eq "$1"
                chmod 0644 "$tmp"
                mv -f "$tmp" "$target"
                """, "desktop-wallpaper", String(size)]
            config.stdin = input
        }
        do {
            try await process.start()
            let status = try await process.wait(timeoutInSeconds: 30)
            guard status.exitCode == 0 else { throw ComputerError("Could not prepare the desktop wallpaper.") }
        } catch {
            input.cancel()
            try? await process.delete()
            throw error
        }
        try await process.delete()
    }

    /// Moves the running computer's card onto a gateway slot, giving it the slot's addresses, or unplugs it (nil).
    // TODO: Going back to NAT needs a restart: the computer would need a new DHCP lease, which only network-init asks for.
    public func plug(_ attachment: GatewayAttachment?) async throws {
        guard let pod else { throw ComputerError("Start the computer first.") }
        if let attachment {
            let output = ComputerOutput()
            let process = try await pod.execInContainer("workspace", processID: "network-plug-" + UUID().uuidString.lowercased()) { config in
                // The addresses are passed as arguments, never interpolated as shell code.
                config.arguments = ["/bin/sh", "-c", """
                    ip address flush dev eth0 && ip address add "$1/24" dev eth0 && ip link set eth0 up \
                        && ip route replace default via "$2" && printf 'nameserver %s\\n' "$2" > /etc/resolv.conf
                    """, "noodle-network", attachment.address, attachment.gateway]
                config.environmentVariables = ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"]
                config.capabilities = ContainerImages.workspaceCapabilities
                config.stdout = output
                config.stderr = output
            }
            try await process.start()
            let status = try await process.wait(timeoutInSeconds: 20)
            try? await process.delete()
            guard status.exitCode == 0 else { throw ComputerError("The computer could not move to its new network.\n\(output.text())") }
        }
        let next: VZNetworkDeviceAttachment? = attachment?.interface.attachment()
        nonisolated(unsafe) let chosen = next
        try await pod.withVirtualMachineInstance { instance in
            guard let machine = instance as? VZVirtualMachineInstance else { throw ComputerError("This computer cannot change networks while running.") }
            let vm = machine.vzVirtualMachine
            try machine.vmQueue.sync {
                guard let card = vm.networkDevices.first else { throw ComputerError("This computer has no network card.") }
                card.attachment = chosen
            }
        }
    }

    /// Containers run only the bundled images; one made from another image cannot start.
    static func requireSupportedImage(_ computer: Computer) throws {
        guard computer.template != nil else {
            throw ComputerError("This computer uses a container image that \(ComputerAppIdentity.name) no longer supports. Move it to the Trash and create a new computer.")
        }
    }

    private func launchDesktop(in runtime: LinuxPod) async throws {
        let output = ComputerOutput()
        let image = guestConfiguration
        // The image's supervisor runs as root and starts the session as its desktop user.
        let process = try await runtime.execInContainer("workspace", processID: "desktop") { config in
            config.arguments = ["/init"]
            config.environmentVariables = image.environmentVariables
            config.stdout = output
            config.stderr = output
        }
        desktopProcess = process
        try await process.start()
        for _ in 0..<60 {
            if output.text().contains("[desktop] ready") { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw ComputerError("The Linux desktop did not start.\n" + output.text())
    }

    func dialDesktopSurface() async throws -> FileHandle {
        guard let pod else { throw ComputerError("The computer is not running.") }
        return try await pod.withVirtualMachineInstance { try await $0.dial(DesktopSurface.port) }
    }

    func openTerminal(io: GuestTerminalIO, onExit: @escaping @Sendable () async -> Void = {}) async throws {
        guard let pod, terminalProcess == nil else { throw ComputerError("The terminal is not available.") }
        let id = UUID()
        terminalID = id
        let guest = guestConfiguration
        let process = try await pod.execInContainer("workspace", processID: "interactive-shell-\(id.uuidString.lowercased())") { config in
            config.arguments = ["/bin/sh", "-c", GuestShell.command]
            config.user = guest.user
            config.environmentVariables = GuestShell.environment(inheriting: guest.environmentVariables)
            config.terminal = true
            config.stdin = io
            config.stdout = io
        }
        guard terminalID == id else {
            try? await process.delete()
            throw CancellationError()
        }
        terminalProcess = process
        terminalIO = io
        do {
            try await process.start()
            try await process.resize(to: .init(width: 80, height: 24))
            guard terminalID == id else { throw CancellationError() }
            terminalMonitor = Task { [weak self] in
                _ = try? await process.wait()
                guard !Task.isCancelled else { return }
                await self?.terminalExited(id: id, process: process, io: io, onExit: onExit)
            }
        } catch {
            try? await process.kill(.kill)
            try? await process.delete()
            if terminalID == id {
                terminalID = nil
                terminalProcess = nil
                terminalIO = nil
            }
            io.finish()
            throw error
        }
    }

    // Separate from the app's personal/recovery terminal. Each remote session
    // owns a distinct PTY, while all sessions share this computer's filesystem.
    func makeProviderTerminal(io: GuestTerminalIO, id: UUID) async throws -> LinuxProcess {
        guard let pod else { throw ComputerError("Start the computer first.") }
        return try await ContainerProcesses.terminal(in: pod, guest: guestConfiguration, io: io, id: id)
    }

    private func terminalExited(id: UUID, process: LinuxProcess, io: GuestTerminalIO,
                                onExit: @escaping @Sendable () async -> Void) async {
        guard terminalID == id else { return }
        try? await process.delete()
        guard terminalID == id else { return }
        terminalID = nil
        terminalProcess = nil
        terminalIO = nil
        terminalMonitor = nil
        io.finish()
        await onExit()
    }

    public func resizeTerminal(columns: Int, rows: Int) async throws {
        guard columns > 0, rows > 0 else { return }
        try await terminalProcess?.resize(to: .init(width: UInt16(clamping: columns), height: UInt16(clamping: rows)))
    }

    public func execute(_ command: String) async throws -> String {
        guard let pod else { throw ComputerError("Start the computer first.") }
        guard commandProcess == nil else { throw ComputerError("A command is already running.") }
        let output = ComputerOutput()
        let guest = guestConfiguration
        let process = try await pod.execInContainer("workspace", processID: UUID().uuidString.lowercased()) { config in
            config.arguments = ["/bin/sh", "-c", "cd /workspace && " + command]
            config.user = guest.user
            config.environmentVariables = GuestShell.environment(inheriting: guest.environmentVariables, terminal: false)
            config.stdout = output
            config.stderr = output
        }
        commandProcess = process
        defer { commandProcess = nil }
        try await process.start()
        do {
            let status = try await process.wait(timeoutInSeconds: 300)
            try await process.delete()
            return output.text() + "\n[Exit \(status.exitCode)]\n"
        } catch {
            try? await process.kill(.kill)
            try? await process.delete()
            throw ComputerError("Command stopped or exceeded the five-minute limit.\n\(output.text())\n\(error.localizedDescription)")
        }
    }


    /// Whether a command runs in the foreground of provider terminal `id`, rather than its shell
    /// waiting at the prompt; nil when the guest cannot tell.
    func providerTerminalRunsCommand(_ id: UUID) async -> Bool? {
        guard let pod else { return nil }
        return await ContainerProcesses.runsCommand(in: pod, guest: guestConfiguration, terminal: id)
    }

    // Independent, non-PTY binary channel. The guest's paths are argv values.
    func makeFileProcess(arguments: [String], input: (any ReaderStream)? = nil,
                         output: any Writer, errors: any Writer) async throws -> LinuxProcess {
        guard let pod else { throw ComputerError("Start the computer to browse its files.") }
        return try await ContainerProcesses.file(in: pod, guest: guestConfiguration, arguments: arguments, input: input, output: output, errors: errors)
    }

    /// Tells `report` when the computer ends by itself, once what is left of it is stopped: its machine may still run,
    /// and must let go of the disks before the computer starts again.
    private func watchForEnd(_ report: @escaping @MainActor @Sendable (ComputerRuntimeEnd) -> Void) {
        guard let pod else { return }
        endWatch = Task { [weak self] in
            let end = await ContainerComputer.waitForEnd(workspace: { try await pod.waitContainer("workspace").exitCode },
                                                         machineEnded: { await ContainerComputer.machineEnded(pod) })
            guard let end, let self, await self.cleanUpEnded(pod) else { return }
            await report(end)
        }
    }

    /// How the computer ended by itself; nil once cancelled. Its workspace container runs for as long as it does. Losing
    /// only the connection that waits for the container says nothing about the computer, so its machine is then looked
    /// at every `interval`.
    static func waitForEnd(workspace: () async throws -> Int32, machineEnded: () async -> Bool,
                           every interval: Duration = .seconds(5)) async -> ComputerRuntimeEnd? {
        while !Task.isCancelled {
            let code = try? await workspace()
            var ended = code != nil
            if !ended { ended = await machineEnded() }
            guard !Task.isCancelled else { return nil }
            // Zero is the computer shut down from inside.
            if ended { return .stopped(code == 0 ? nil : ComputerError("The computer stopped unexpectedly. It may have run out of memory.")) }
            try? await Task.sleep(for: interval)
        }
        return nil
    }

    private static func machineEnded(_ pod: LinuxPod) async -> Bool {
        let ended = try? await pod.withVirtualMachineInstance { instance -> Bool in
            guard let machine = instance as? VZVirtualMachineInstance else { return false }
            let vm = machine.vzVirtualMachine
            return machine.vmQueue.sync { vm.state == .stopped || vm.state == .error }
        }
        return ended ?? false
    }

    /// False once Stop has taken over.
    private func cleanUpEnded(_ ended: LinuxPod) async -> Bool {
        guard !Task.isCancelled, pod === ended else { return false }
        // Not cancelled by the clean-up, which runs in it.
        endWatch = nil
        let task = Task { _ = try? await self.tearDown(ended) }
        cleanUp = task
        await task.value
        cleanUp = nil
        return true
    }

    public func stop() async throws {
        if let cleanUp { return await cleanUp.value }
        guard let pod else { return }
        endWatch?.cancel()
        endWatch = nil
        try await tearDown(pod)
    }

    private func tearDown(_ pod: LinuxPod) async throws {
        // Invalidate before awaiting cleanup: an exiting shell must not reopen
        // itself while the computer is being stopped.
        terminalID = nil
        terminalMonitor?.cancel()
        terminalMonitor = nil
        terminalIO?.finish()
        if let process = terminalProcess {
            try? await process.kill(.kill)
            _ = try? await process.wait(timeoutInSeconds: 3)
            try? await process.delete()
        }
        terminalProcess = nil
        terminalIO = nil
        try? await commandProcess?.kill(.kill)
        if let process = desktopProcess {
            try? await process.kill(.term)
            if (try? await process.wait(timeoutInSeconds: 3)) == nil {
                try? await process.kill(.kill)
            }
            try? await process.delete()
        }
        desktopProcess = nil
        try? await pod.killContainer("workspace", signal: .term)
        if (try? await pod.waitContainer("workspace", timeoutInSeconds: 5)) == nil {
            try? await pod.killContainer("workspace", signal: .kill)
        }
        try? await pod.withVirtualMachineInstance { vm in
            let agent = try await vm.dialAgent()
            do { try await agent.sync(); try await agent.close() }
            catch { try? await agent.close(); throw error }
        }
        try await pod.stop()
        self.pod = nil
        commandProcess = nil
        desktopProcess = nil
        await display?.surface.close()
        display = nil
    }
}

extension ContainerComputer: ComputerRuntime {
    @MainActor public func start(in session: ComputerSession, store: ComputerStore) async throws {
        let computer = session.computer
        let text = try await start(
            computer: computer, directory: store.library.directory(for: computer.id), cache: store.cache, kernel: store.kernel,
            network: try await store.network?(session) ?? .nat, desktopWallpaper: store.desktopWallpaper)
        session.append(text)
        session.display = await display
        if !computer.hasDesktop {
            let terminal = GuestTerminal()
            session.terminal = terminal
            try await store.connectTerminal(terminal, session: session, runtime: self)
        }
        await watchForEnd { [weak self] end in self?.onEnd?(end) }
    }

    @MainActor public func stop(force: Bool) async throws -> ComputerStopOutcome {
        try await stop()
        return .stopped
    }

    @MainActor public func cleanUpFailedStart() async -> Bool {
        try? await stop()
        return true
    }

    @MainActor public var onEnd: ((ComputerRuntimeEnd) -> Void)? {
        get { endReport.handler }
        set { endReport.handler = newValue }
    }

    @MainActor public func openShell() async throws -> any ComputerShell {
        let id = UUID(), io = GuestTerminalIO()
        let process = try await makeProviderTerminal(io: io, id: id)
        return ContainerShell(id: id, io: io, process: process, foreground: { await self.providerTerminalRunsCommand(id) })
    }

    @MainActor public func transfer(_ direction: ComputerFileTransfer, path: String, staging: URL) async throws -> (path: String, bytes: Int64) {
        let files = GuestFiles(runtime: self)
        return try await direction.run(path: path, staging: staging, home: { try await files.homeDirectory() },
                                       upload: { try await files.upload($0, to: $1) },
                                       download: { try await files.download($0, to: $1) })
    }

    /// A desktop shows its screen; a shell container shows its shell.
    @MainActor public func hasScreen(in session: ComputerSession) -> Bool { session.display != nil }

    @MainActor public func previewImage(in session: ComputerSession, store: ComputerStore) async throws -> Data? {
        guard let display = session.display else { throw ComputerError("This computer has no display.") }
        return await ComputerPreviewSnapshot.capture(valid: {
            session.phase == .running && session.display === display && store.sessions.contains(where: { $0 === session })
        }) { try await display.surface.frame().image }
    }

    /// A desktop once its machine is there; a shell container shows only its terminal.
    @MainActor public func surface(in session: ComputerSession) -> ComputerSurface {
        guard let display = session.display, display.machine != nil else { return .none }
        return .display(display)
    }

    @MainActor public func makeFilesModel(computerID: UUID) -> ComputerFilesModel? {
        ComputerFilesModel(service: GuestFiles(runtime: self), computerID: computerID)
    }

    /// A desktop's own terminal, separate from its desktop's processes. A shell container's terminal opened when
    /// it started and reconnects by itself.
    @MainActor public func openTerminal(in session: ComputerSession, store: ComputerStore) async throws {
        guard session.computer.hasDesktop else { return }
        let terminal = GuestTerminal()
        session.terminal = terminal
        do { try await store.connectTerminal(terminal, session: session, runtime: self) } catch {
            if session.phase == .running, session.runtime === self { session.terminal = nil }
            throw error
        }
    }

    /// The guest serves its own screen: the Mac's view of it cannot be captured.
    @MainActor public func liveScreen(in session: ComputerSession) -> ComputerLiveScreen? {
        guard let display = session.display else { return nil }
        return ComputerLiveScreen(key: "display:\(session.id)", capture: {
            try await display.surface.frame()
        }, apply: { input in
            try await display.surface.send(input)
        }, canPaste: { true })
    }
}

/// Keeps a container's `onEnd`, which is the main actor's, for its runtime, an actor of its own.
@MainActor private final class ContainerEndReport {
    var handler: ((ComputerRuntimeEnd) -> Void)?
    nonisolated init() {}
}

struct ContainerKindBehavior: ComputerKindBehavior {
    let capabilities = ComputerKindCapabilities(resourceEditing: true, terminalAndFiles: true, imageUpgrade: true)
    /// Clients make containers, so they may delete them too.
    let clientService: ComputerClientService? = ComputerClientService(deletion: true)

    /// One whose stop failed is started again.
    @MainActor func makeRuntime(for session: ComputerSession, in store: ComputerStore) async throws -> any ComputerRuntime {
        session.runtime as? ContainerComputer ?? ContainerComputer()
    }

    func idleMessage(for computer: Computer, phase: ComputerPhase) -> String {
        guard !computer.hasDesktop else { return Self.desktopIdleMessage(phase) }
        return phase.busy ? "Opening the terminal…" : "Start this computer to open its terminal."
    }
}
