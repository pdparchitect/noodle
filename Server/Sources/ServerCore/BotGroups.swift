// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#endif
import Foundation
import HubCore
import NoodleCore
import NoodleHarnessExecution

/// The control groups noodled keeps its bots in on Linux, so the kernel holds them to the file's limits:
///
///     <noodled's own group>        as systemd made it for the service, delegated to noodled
///     ├── server                   noodled itself, since a group holding processes cannot limit groups inside it
///     └── bots                     every bot together, held to the file's `limits`
///         ├── <person>             each person's bots together, held to their plan's `limits`
///         └── nobody               bots nobody owns, held only by `bots`
///
/// A limit inside another can only be tighter: the kernel holds a group to its own and to every one above it.
public final class BotGroups {
    public let root: URL
    /// The machine's memory, in bytes, which a share of memory is a part of.
    private let memory: UInt64
    /// Whether systemd delegated the unit's group, by its name; nil when it cannot say.
    private let delegated: (String) -> Bool?

    public init(root: URL, memory: UInt64, delegated: ((String) -> Bool?)? = nil) {
        self.root = root
        self.memory = memory
        let user = root.path.contains("/user@")
        self.delegated = delegated ?? { BotGroups.systemdDelegates($0, user: user) }
    }

    /// What systemd says of `unit`'s Delegate=, or nil when it cannot be asked.
    private static func systemdDelegates(_ unit: String, user: Bool) -> Bool? {
        let systemctl = Process(), output = Pipe()
        systemctl.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        systemctl.arguments = ["systemctl"] + (user ? ["--user"] : []) + ["show", "-p", "Delegate", "--value", unit]
        systemctl.standardOutput = output
        systemctl.standardError = FileHandle.nullDevice
        guard (try? systemctl.run()) != nil else { return nil }
        let answer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        systemctl.waitUntilExit()
        guard systemctl.terminationStatus == 0, ["yes", "no"].contains(answer) else { return nil }
        return answer == "yes"
    }

    /// noodled's own group, with the machine's memory; nil off Linux or without cgroup v2.
    public static func current() -> BotGroups? {
        #if os(Linux)
        guard let line = (try? String(contentsOfFile: "/proc/self/cgroup", encoding: .utf8))?
                .split(separator: "\n").first(where: { $0.hasPrefix("0::") }),
              let info = try? String(contentsOfFile: "/proc/meminfo", encoding: .utf8),
              let total = info.split(separator: "\n").first(where: { $0.hasPrefix("MemTotal:") })?
                .split(separator: " ").dropFirst().first.flatMap({ UInt64($0) }) else { return nil }
        return BotGroups(root: URL(fileURLWithPath: "/sys/fs/cgroup").appendingPathComponent(String(line.dropFirst(3)), isDirectory: true),
                         memory: total * 1024)
        #else
        return nil
        #endif
    }

    /// Why noodled cannot keep its bots in groups of their own here, or nil when it can.
    public func problem() -> String? {
        let controllers = ((try? String(contentsOf: root.appendingPathComponent("cgroup.controllers"), encoding: .utf8)) ?? "")
            .split(whereSeparator: \.isWhitespace)
        let writable = ["cgroup.subtree_control", "cgroup.procs"].allSatisfy { FileManager.default.isWritableFile(atPath: root.appendingPathComponent($0).path) }
            && FileManager.default.isWritableFile(atPath: root.path)
        // In a person's own session every group under their manager is theirs to write, delegated or not, and
        // systemd may undo what it was not told about; so where noodled runs as a unit, systemd is asked.
        let unit = root.lastPathComponent
        let isUnit = unit.hasSuffix(".service") || unit.hasSuffix(".scope")
        guard controllers.contains("memory"), controllers.contains("pids"), writable, !isUnit || delegated(unit) != false else {
            return "noodled cannot hold its bots to the file's limits: its control group, \(root.path), is not its own to divide. "
                + "Add Delegate=memory pids to its service, as in the noodled.service it comes with, or take limits out of the file."
        }
        return nil
    }

    /// Moves noodled aside and makes the group all bots share, held to the server's `limits`. Before anything starts.
    public func prepare(limits: ResourceLimits?) throws {
        let server = try make("server").appendingPathComponent("cgroup.procs")
        try write("\(getpid())", to: server)
        // Whatever else shares noodled's group goes with it, as a container's other processes do: a group still
        // holding processes cannot hand controllers to the groups inside it. One that ended meanwhile is gone already.
        for _ in 0..<10 {
            let left = ((try? String(contentsOf: root.appendingPathComponent("cgroup.procs"), encoding: .utf8)) ?? "")
                .split(whereSeparator: \.isNewline)
            if left.isEmpty { break }
            for process in left { try? write(String(process), to: server) }
        }
        try write("+memory +pids", to: root.appendingPathComponent("cgroup.subtree_control"))
        let bots = try make("bots")
        try hold(bots, to: limits)
        try write("+memory +pids", to: bots.appendingPathComponent("cgroup.subtree_control"))
    }

    /// The group `person`'s bots share, held to their plan's `limits` as the file says now; nobody's without a person.
    public func group(forPerson person: UUID?, limits: ResourceLimits?) throws -> URL {
        let group = try make("bots/" + (person?.uuidString.lowercased() ?? "nobody"))
        try hold(group, to: limits)
        return group
    }

    private func hold(_ group: URL, to limits: ResourceLimits?) throws {
        try write(limits?.memory.map { "\($0.bytes(of: memory))" } ?? "max", to: group.appendingPathComponent("memory.max"))
        try write(limits?.processes.map(String.init) ?? "max", to: group.appendingPathComponent("pids.max"))
        // Otherwise a bot over its memory would carry on in swap, slowing the whole machine instead of stopping.
        let swap = group.appendingPathComponent("memory.swap.max")
        if FileManager.default.fileExists(atPath: swap.path) { try write(limits?.memory == nil ? "max" : "0", to: swap) }
    }

    private func make(_ path: String) throws -> URL {
        let group = root.appendingPathComponent(path, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: group, withIntermediateDirectories: false)
        } catch where FileManager.default.fileExists(atPath: group.path) {
        } catch {
            throw HarnessSetupError("noodled could not make the control group \(group.path): \(error.localizedDescription)")
        }
        return group
    }

    /// Not atomically: control group files are written in place.
    private func write(_ value: String, to file: URL) throws {
        do { try Data(value.utf8).write(to: file) } catch {
            throw HarnessSetupError("noodled could not set \(file.path) to \(value): \(error.localizedDescription)")
        }
    }
}

/// Where each of the server's bots runs: in its owner's group, held to their plan's limits as the file says when
/// the bot starts. Nothing is placed where the file sets no limits.
@MainActor public final class BotPlacement {
    private let groups: BotGroups?
    private let configuration: ServerConfiguration
    /// Who owns each bot; set once the server has read who is who.
    var access: HubAccess?

    init(groups: BotGroups?, configuration: ServerConfiguration) {
        self.groups = groups
        self.configuration = configuration
    }

    /// The group `bot` runs in, made ready with its owner's plan's limits; nil where the file sets none.
    func group(forBot bot: UUID) throws -> URL? {
        guard let groups else { return nil }
        // The owner's plan as the Hub keeps it; the file says what that plan's limits are.
        let owner = access?.owner(ofBot: bot)
        let plan = access?.users.first { $0.id == owner }.flatMap { user in access?.plans.first { $0.id == user.plan } }
        let limits = plan.flatMap { plan in
            configuration.plans.first { $0.name == plan.name || (plan.isDefault && $0.name == ServerConfiguration.defaultPlan) }?.limits
        }
        return try groups.group(forPerson: owner, limits: limits)
    }

    #if os(Linux)
    /// The sandbox for the bot working in `workspace`, in its group. One that cannot be placed is refused, rather
    /// than run without its limits.
    func isolation(forWorkspace workspace: URL) -> HarnessSandbox {
        guard groups != nil else { return HarnessSandbox() }
        guard let bot = UUID(uuidString: AgentStorageLayout(workspace: workspace).package.lastPathComponent) else {
            return HarnessSandbox(refusal: "noodled could not tell which bot works in \(workspace.path), to hold it to its limits.")
        }
        do { return HarnessSandbox(group: try group(forBot: bot)) } catch {
            return HarnessSandbox(refusal: error.localizedDescription)
        }
    }
    #endif
}
