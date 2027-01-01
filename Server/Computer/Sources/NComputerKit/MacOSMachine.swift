// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import ComputerContainers
import Foundation
import Glibc

/// The macOS ncomputerd installs: one release, pinned with each ncomputerd release, as its Setup Assistant steps are
/// recorded for that release alone (MacOSSetup.steps).
/// TODO: Apple's licence lets macOS run in virtual machines on Apple-branded hardware only. An Apple silicon Mac
/// running Linux is that hardware, but whether running macOS under another system's hypervisor is covered is not
/// settled; ask before Noodle Server says it does in its README. ncomputerd agrees to the licence on its
/// administrator's behalf when it goes through Setup Assistant, as the user decided on 2026-12-27.
enum MacOSRelease {
    static let version = "27.3.1"
    static let build = "26C91"
    static let installer = URL(string: "https://updates.cdn-apple.com/2026FallFCS/b4fd2908-58c9-4027-b19b-0a631089ba22/UniversalMac_27.3.1_26C91_Restore.ipsw")!
    static let size: Int64 = 25_731_481_818
    static let sha1 = "5069a448777fa91c545c0175efa9fae459804ea1"
}

/// A macOS base: Apple's restore of MacOSRelease, its first start done by reims-ctl and Setup Assistant gone through,
/// with Noodle's agent in it. Every macOS computer is a thin disk over a base, which is never written again: each
/// release's base has a folder of its own, and a new one never replaces an old one that computers are made over.
/// TODO: Remove a base no computer is made over any more, once a newer one is current.
struct MacOSBase: Equatable, Sendable {
    /// Raised when what a base holds changes, as its setup or agent.
    static let version = 3
    /// Its disk's size, which every computer made from it keeps.
    static let diskGiB = 96

    let folder: URL

    /// The base of the release this ncomputerd installs, in its data folder.
    static func current(in data: URL) -> MacOSBase {
        MacOSBase(folder: data.appendingPathComponent("macOS/\(MacOSRelease.build)-\(version)", isDirectory: true))
    }

    var disk: URL { folder.appendingPathComponent("disk.img") }
    /// The machine's auxiliary storage, which the firmware writes: each computer has its own copy.
    var aux: URL { folder.appendingPathComponent("aux.img") }
    /// reims-ctl's settled bundle, which the firmware is given in memory: the machine's boot policy and device tree.
    var config: URL { folder.appendingPathComponent("config.cpio") }
    /// The account's password, which every computer made from it shares, for whoever signs in themselves.
    var password: URL { folder.appendingPathComponent("password") }
    private var record: URL { folder.appendingPathComponent("base.json") }

    /// The machine's identity, which macOS's boot policy is made for, so every computer made from the base has it.
    /// TODO: Every computer from one base shares its ECID and serial number. Nothing signs in to Apple in them, so
    /// nothing has noticed, but an Apple Account in two at once may be refused. Giving each its own would mean a restore
    /// and first start each, about five minutes and 15 GB more.
    struct Identity: Codable, Equatable, Sendable {
        let ecid: String
        let serial: String

        init(ecid: String, serial: String) { self.ecid = ecid; self.serial = serial }

        /// Read from reims-ctl's record of a machine, its vm.toml.
        init?(record: String) {
            func value(_ key: String) -> String? {
                record.split(separator: "\n").lazy.compactMap { line -> String? in
                    let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    guard parts.count == 2, parts[0] == key, parts[1].hasPrefix("\""), parts[1].hasSuffix("\""), parts[1].count > 2 else { return nil }
                    return String(parts[1].dropFirst().dropLast())
                }.first
            }
            guard let ecid = value("ecid"), let serial = value("serial") else { return nil }
            self.init(ecid: ecid, serial: serial)
        }
    }

    var identity: Identity? {
        (try? Data(contentsOf: record)).flatMap { try? JSONDecoder().decode(Identity.self, from: $0) }
    }

    var isCurrent: Bool {
        identity != nil && [disk, aux, config].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Keeps the identity and password, which makes the base current, and leaves its files only to be read.
    func finish(identity: Identity, password: String) throws {
        guard FileManager.default.createFile(atPath: self.password.path, contents: Data(password.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ComputerError("Cannot keep the macOS password.")
        }
        for file in [disk, aux, config] { try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path) }
        try JSONEncoder().encode(identity).write(to: record, options: .atomic)
    }

    /// The settled bundle that `reims-ctl command` puts in the QEMU command it prints.
    static func bundle(in command: String) -> URL? {
        guard let start = command.range(of: "loader,file=") else { return nil }
        let rest = command[start.upperBound...]
        guard let end = rest.firstIndex(where: { $0 == "," || $0 == "'" || $0 == " " }) else { return nil }
        let path = String(rest[..<end])
        return path.hasSuffix(".cpio") ? URL(fileURLWithPath: path) : nil
    }

    /// What reims-ctl adds to the base's first start, in `making`: the agent's card, which also serves the setup files.
    static func firstStartArguments(in making: URL) -> [String] {
        ["-netdev", MacOSMachine.agentNetwork(socket: making.appendingPathComponent("agent.sock"),
                                              setup: making.appendingPathComponent("setup.tar")),
         "-device", "virtio-net-pci,netdev=agent,mac=52:54:00:4e:00:01,romfile="]
    }

    /// What Terminal runs in the base: fetches the setup files from the agent's card and runs the setup script, which
    /// asks for the account's password.
    static let setupCommand = "mkdir -p /tmp/noodle && nc -w 5 10.0.3.101 80 | tar -x -C /tmp/noodle && sudo zsh /tmp/noodle/setup.sh"
}

/// A macOS computer as ncomputerd runs it, on reims' QEMU and its vmapple machine, as `reims-ctl command` prints it
/// for a finished machine, with the computer's own disk, auxiliary storage and cards. Its folder holds `disk.qcow2`,
/// thin over the base's disk, `aux.img`, the base's copied, and `run`, with QEMU's monitor, the agent's socket and
/// QEMU's process id.
struct MacOSMachine: Sendable {
    let folder: URL
    let id: UUID
    let base: MacOSBase
    let identity: MacOSBase.Identity
    let cpus: Int
    let memoryGiB: Int
    /// Off, the computer has only the agent's card, which reaches nothing but ncomputerd, as on the Mac.
    var network = true

    var disk: URL { folder.appendingPathComponent("disk.qcow2") }
    var aux: URL { folder.appendingPathComponent("aux.img") }
    var run: URL { folder.appendingPathComponent("run", isDirectory: true) }
    var monitor: URL { run.appendingPathComponent("qmp.sock") }
    var agentSocket: URL { run.appendingPathComponent("agent.sock") }
    var processFile: URL { run.appendingPathComponent("qemu.pid") }

    /// Its cards' addresses, from its id, so they stay the same each start without being kept.
    var addresses: (network: String, agent: String) {
        let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        func address(_ part: ArraySlice<UInt8>) -> String { "52:54:00:" + part.map { String(format: "%02x", $0) }.joined(separator: ":") }
        return (address(bytes[0..<3]), address(bytes[3..<6]))
    }

    /// qemu-img's arguments for the computer's disk, thin over the base's, the size of it.
    var thinDisk: [String] { ["create", "-q", "-f", "qcow2", "-b", base.disk.path, "-F", "raw", disk.path] }

    /// The agent's card: it reaches nothing but ncomputerd's socket for the agent, and, while the base is made, the
    /// setup files, which slirp hands over as a program's output to whoever connects.
    /// TODO: The agent would be better on a virtio socket or console, as Windows' is. macOS hangs at boot with QEMU's
    /// virtio-serial, and reims' vmapple machine has no vsock; this card is what works.
    static func agentNetwork(socket: URL, setup: URL? = nil) -> String {
        var network = "user,id=agent,ipv6=off,restrict=on,net=10.0.3.0/24,guestfwd=tcp:10.0.3.100:7000-unix:\(socket.path),,server=on,,wait=off"
        if let setup { network += ",guestfwd=tcp:10.0.3.101:80-cmd:cat \(setup.path)" }
        return network
    }

    /// QEMU's arguments, `firmware` being Ambrosia's image.
    /// TODO: The disk has no discard: what macOS frees stays in the thin disk until the computer is made again.
    /// TODO: reims' live view encodes HEVC 4:4:4, which some players show green; the screen here is QEMU's screendump.
    func arguments(firmware: URL) -> [String] {
        let memory = "\(memoryGiB * 1024)M"
        let addresses = addresses
        let internet = network ? ["-netdev", "user,id=net0,ipv6=off", "-device", "virtio-net-pci,netdev=net0,mac=\(addresses.network),romfile="] : []
        return [
            "-name", "noodle-macos-\(id.uuidString.prefix(8).lowercased())",
            "-accel", "kvm",
            "-machine", "vmapple,uuid=\(identity.ecid),memory-backend=ram,dump-guest-core=off",
            "-m", memory,
            "-global", "vmapple-cfg.serial=\(identity.serial)",
            "-object", "memory-backend-memfd,id=ram,size=\(memory),share=on,prealloc=on",
            "-smp", "\(cpus)",
            "-bios", firmware.path,
            "-drive", "file=\(aux.path),if=pflash,format=raw",
            "-drive", "file=\(disk.path),if=pflash,format=qcow2,readonly=on,file.locking=off",
            "-drive", "file=\(aux.path),if=none,id=aux,format=raw",
            "-drive", "file=\(disk.path),if=none,id=root,format=qcow2",
            "-device", "vmapple-virtio-blk-pci,variant=aux,drive=aux",
            "-device", "vmapple-virtio-blk-pci,variant=root,drive=root",
        ] + internet + [
            "-netdev", Self.agentNetwork(socket: agentSocket),
            "-device", "virtio-net-pci,netdev=agent,mac=\(addresses.agent),romfile=",
            "-device", "reims-graphics-pci,id=gfx",
            "-global", "qemu-xhci.p2=7", "-global", "qemu-xhci.p3=7",
            "-device", "loader,file=\(base.config.path),addr=0x120000000,force-raw=on",
            "-display", "none", "-serial", "none", "-monitor", "none",
            "-qmp", "unix:\(monitor.path),server=on,wait=off",
            "-pidfile", processFile.path,
            "-daemonize",
        ]
    }

    /// What reims' QEMU is run with: the GPU's log kept to warnings, and Asahi's Vulkan driver letting vertex shaders
    /// store, which macOS's need.
    static let environment = ["REIMS_VGPU_LOG=warn", "hk_enable_vertex_pipeline_stores_atomics=true"]
}

/// What macOS computers run on, which ncomputerd's runtime brings for Apple silicon: reims' QEMU, with its vmapple
/// machine and GPU, reims-ctl, which restores macOS and starts it the first time, and Ambrosia's firmware.
struct MacOSRuntime: Sendable {
    let folder: URL

    var qemu: URL { folder.appendingPathComponent("bin/qemu-system-aarch64") }
    var reimsCtl: URL { folder.appendingPathComponent("bin/reims-ctl") }
    var firmwareFolder: URL { folder.appendingPathComponent("share/ambrosia", isDirectory: true) }
    var firmware: URL? {
        ((try? FileManager.default.contentsOfDirectory(at: firmwareFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("ambrosia-") && $0.pathExtension == "bin" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.last
    }

    /// `macos` in the runtime beside ncomputerd, or in `Runtime` in its data folder.
    static func find(runtime: URL, data: URL) -> MacOSRuntime? {
        [runtime.appendingPathComponent("macos"), data.appendingPathComponent("Runtime/macos")]
            .map(MacOSRuntime.init(folder:))
            .first { access($0.qemu.path, X_OK) == 0 && access($0.reimsCtl.path, X_OK) == 0 && $0.firmware != nil }
    }
}

/// Noodle's agent for macOS and its setup: `macos-guest` beside ncomputerd, as its release brings them, the agent
/// built on a Mac from Computer/Resources/Agent/NoodleAgent.swift.
public enum MacOSGuestFiles {
    public static let names = ["noodle-agent", "setup.sh", "org.noodle.agent.plist"]

    public static func find(beside program: URL) -> URL? {
        let folder = program.deletingLastPathComponent()
        return [folder.appendingPathComponent("macos-guest"), folder.appendingPathComponent("../share/ncomputerd/macos-guest")]
            .first { candidate in names.allSatisfy { FileManager.default.fileExists(atPath: candidate.appendingPathComponent($0).path) } }
    }

    public static var current: URL? { find(beside: ContainerTools.program) }
}
