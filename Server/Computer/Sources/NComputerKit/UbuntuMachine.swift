// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import ComputerContainers
import Foundation
import Glibc

/// The Ubuntu ncomputerd installs: the current cloud image of one LTS release, from Canonical, for this machine's
/// processor. Its point releases and updates come with each image; a newer LTS is a release of its own.
enum UbuntuRelease {
    static let version = "24.04"
    static let name = "Ubuntu \(version)"
    /// Where Canonical publishes the release's current cloud images, with SHA256SUMS beside them.
    static let folder = URL(string: "https://cloud-images.ubuntu.com/releases/\(version)/release/")!

    static func image(for architecture: WindowsArchitecture) -> String {
        "ubuntu-\(version)-server-cloudimg-\(architecture == .arm64 ? "arm64" : "amd64").img"
    }

    /// The checksum SHA256SUMS gives `image`.
    static func sum(of image: String, in sums: String) -> String? {
        sums.split(separator: "\n").lazy.compactMap { line -> String? in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*")) == image else { return nil }
            return String(parts[0])
        }.first
    }
}

/// An Ubuntu base: the cloud image, grown, with the desktop, the account bots use and Noodle's agent installed, and
/// cloud-init cleaned so each computer made from it sets itself up as a new machine. Every Ubuntu computer is a thin
/// disk over a base, which is never written again: each version of the base has a folder of its own, as macOS's do.
/// TODO: Remove a base no computer is made over any more, once a newer one is current.
struct UbuntuBase: Equatable, Sendable {
    /// Raised when what a base holds changes, as its setup or agent.
    static let version = 2
    /// Its disk's size: room for the desktop. Each computer's disk is larger.
    static let diskGiB = 32
    /// The free space making one takes: the image, the base as the desktop fills it, and some to spare.
    static let roomGiB = 16

    /// Says how much room making a base takes when `available` bytes are not enough.
    static func checkRoom(available: Int64) throws {
        guard available < Int64(roomGiB) << 30 else { return }
        throw ComputerError("Setting up Ubuntu needs \(roomGiB) GB free where Noodle Computer keeps its computers, and there are \(available >> 30) GB.")
    }

    let folder: URL

    static func current(in data: URL) -> UbuntuBase {
        UbuntuBase(folder: data.appendingPathComponent("Linux/ubuntu-\(UbuntuRelease.version)-\(version)", isDirectory: true))
    }

    var disk: URL { folder.appendingPathComponent("disk.qcow2") }
    var variables: URL { folder.appendingPathComponent("efivars.fd") }
    /// The account's password, which every computer made from it shares, for whoever signs in themselves.
    var password: URL { folder.appendingPathComponent("password") }
    private var record: URL { folder.appendingPathComponent("base.json") }

    var isCurrent: Bool {
        [record, disk, variables].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Keeps the password, leaves its files only to be read, and marks it current.
    func finish(password: String) throws {
        guard FileManager.default.createFile(atPath: self.password.path, contents: Data(password.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ComputerError("Cannot keep the Ubuntu password.")
        }
        for file in [disk, variables] { try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path) }
        try JSONEncoder().encode(["release": UbuntuRelease.version]).write(to: record, options: .atomic)
    }
}

/// An Ubuntu computer under QEMU and KVM, in its own folder: `disk.qcow2`, thin over its base's; `efivars.fd`, its copy
/// of the firmware's variables; `seed.iso`, what cloud-init reads at its first start; and while it runs, `run`, with
/// QEMU's monitor, the agent's socket and its process id, and the base's console while it is made. Noodle's agent in it is reached through the
/// virtio-serial port org.noodle.agent, as Windows' is.
struct UbuntuMachine: Sendable {
    let folder: URL
    let id: UUID
    let firmware: WindowsFirmware
    let cpus: Int
    let memoryGiB: Int
    var architecture: WindowsArchitecture = .current
    /// Whether its console is written to `console`: only the base's, while it is made, for whoever looks into a setup
    /// that failed. A computer's could grow without end, on the server's disk rather than its own.
    var keepsConsole = false
    /// Off, the computer has no network card, rather than none named, which would have QEMU add its own.
    var network = true

    var disk: URL { folder.appendingPathComponent("disk.qcow2") }
    var variables: URL { folder.appendingPathComponent("efivars.fd") }
    var seed: URL { folder.appendingPathComponent("seed.iso") }
    var run: URL { folder.appendingPathComponent("run", isDirectory: true) }
    var monitor: URL { run.appendingPathComponent("qmp.sock") }
    var agentSocket: URL { run.appendingPathComponent("agent.sock") }
    var console: URL { run.appendingPathComponent("console.log") }
    var processFile: URL { run.appendingPathComponent("qemu.pid") }

    /// qemu-img's arguments for the computer's disk, thin over `base`, which it reads and never changes.
    func thinDisk(on base: URL, gibibytes: Int) -> [String] {
        ["create", "-q", "-f", "qcow2", "-b", base.path, "-F", "qcow2", disk.path, "\(gibibytes)G"]
    }

    /// QEMU's arguments, with `seed` as a disc cloud-init finds by its label. Without `virtioGPU`, which not every QEMU
    /// has, Ubuntu shows on the firmware's framebuffer on Arm, as Windows does, and on a PC's standard VGA.
    func arguments(seed: URL?, virtioGPU: Bool) -> [String] {
        let size = WindowsDisplayMode.pixels(for: nil)
        var arguments = [
            "-name", "noodle-linux-\(id.uuidString.prefix(8).lowercased())",
            "-machine", architecture == .arm64 ? "virt,gic-version=3,highmem=on" : "q35", "-accel", "kvm", "-cpu", "host",
            "-smp", "\(cpus)", "-m", "\(memoryGiB)G",
            "-drive", "if=pflash,format=raw,readonly=on,file=\(firmware.code.path)",
            "-drive", "if=pflash,format=raw,file=\(variables.path)",
            "-drive", "if=none,id=disk,file=\(disk.path),format=qcow2,discard=unmap",
            "-device", "virtio-blk-pci,drive=disk,bootindex=0",
            "-device", virtioGPU ? "virtio-gpu-pci,xres=\(size.width),yres=\(size.height)"
                : architecture == .arm64 ? "ramfb" : "VGA,xres=\(size.width),yres=\(size.height)",
            "-device", "qemu-xhci,id=xhci", "-device", "usb-kbd", "-device", "usb-tablet",
            "-object", "rng-random,filename=/dev/urandom,id=rng0", "-device", "virtio-rng-pci,rng=rng0",
            "-device", "virtio-serial-pci,id=serial0",
            "-chardev", "socket,id=agent,path=\(agentSocket.path),server=on,wait=off",
            "-device", "virtserialport,bus=serial0.0,chardev=agent,name=org.noodle.agent",
            "-nic", network ? "user,model=virtio-net-pci" : "none",
            "-serial", keepsConsole ? "file:\(console.path)" : "none",
            "-qmp", "unix:\(monitor.path),server=on,wait=off",
            "-pidfile", processFile.path,
            "-display", "none",
        ]
        if let seed { arguments += ["-drive", "if=none,id=seed,file=\(seed.path),format=raw,readonly=on", "-device", "virtio-blk-pci,drive=seed"] }
        return arguments + ["-daemonize"]
    }
}

/// What makes Ubuntu set itself up with no one there: cloud-init's files, on a disc labelled cidata. The base's install
/// the desktop and the account, run the agent's setup.sh from the same disc, and restart into the desktop, where the
/// agent says hello, or turn it off if the setup failed, so ncomputerd hears at once; each computer's give it a name
/// and an identity of its own.
enum UbuntuSetup {
    /// The account bots work as, as on Noodle Computer's other systems.
    static let account = "agent"

    static func baseUserData(password: String) -> String {
        """
        #cloud-config
        users:
          - name: \(account)
            gecos: \(account)
            shell: /bin/bash
            groups: [adm, sudo]
            sudo: "ALL=(ALL) NOPASSWD:ALL"
            lock_passwd: false
        chpasswd:
          expire: false
          users:
            - name: \(account)
              password: "\(password)"
              type: text
        package_update: true
        package_upgrade: true
        packages: [ubuntu-desktop-minimal, wl-clipboard, xclip]
        # Restarted only once the setup worked: cloud-init restarting regardless would win over turning it off.
        runcmd:
          - [sh, -c, "mkdir -p /run/noodle && mount -o ro /dev/disk/by-label/cidata /run/noodle && sh /run/noodle/setup.sh && touch /run/noodle-ready || poweroff"]
        power_state:
          mode: reboot
          condition: test -f /run/noodle-ready

        """
    }

    /// A computer's: no account besides the base's, as cloud-init otherwise makes its default one, and its name known
    /// to itself, which sudo looks up.
    static let computerUserData = """
        #cloud-config
        users: []
        manage_etc_hosts: localhost

        """

    static func metaData(instance: String, hostname: String) -> String {
        "instance-id: \(instance)\nlocal-hostname: \(hostname)\n"
    }

    /// A computer's name as a host name: lower-case letters, digits and hyphens, at most 63 of them.
    static func hostname(for name: String) -> String {
        var name = String(name.lowercased().unicodeScalars.map { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? Character($0) : "-" })
        while name.contains("--") { name = name.replacingOccurrences(of: "--", with: "-") }
        name = String(name.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(63))
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return name.isEmpty ? "ubuntu" : name
    }
}

/// Noodle's agent for Linux and Ubuntu's setup of it: `ubuntu-guest` beside ncomputerd, as its release brings them,
/// the agent built from Computer/Resources/Agent, its setup from Computer/Resources/Linux/guest.
public enum UbuntuGuestFiles {
    public static let names = ["noodle-agent", "setup.sh", "noodle-agent.service"]

    public static func find(beside program: URL) -> URL? {
        let folder = program.deletingLastPathComponent()
        return [folder.appendingPathComponent("ubuntu-guest"), folder.appendingPathComponent("../share/ncomputerd/ubuntu-guest")]
            .first { candidate in names.allSatisfy { FileManager.default.fileExists(atPath: candidate.appendingPathComponent($0).path) } }
    }

    public static var current: URL? { find(beside: ContainerTools.program) }
}
