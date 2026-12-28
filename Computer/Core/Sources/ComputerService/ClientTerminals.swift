// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation

/// Clients' shells on a provider's computers: whose each is, on which computer and in which run of it, within limits,
/// and closed when an agent leaves one idle. ncomputerd and Noodle Computer's `ComputerProvider` on the Mac both keep
/// their shells here.
@MainActor public final class ClientTerminals {
    /// One client's shell.
    @MainActor public final class Terminal {
        public let computerID: UUID
        /// Who opened it: the caller and, for a bot, which bot.
        public let owner: String
        /// A person's own terminal, never closed for being idle.
        public let person: Bool
        /// The run of the computer it was opened in; it goes with it.
        public let run: AnyObject
        public let shell: any ComputerShell
        public let opened: Date
        public var touched: Date

        init(computerID: UUID, owner: String, person: Bool, run: AnyObject, shell: any ComputerShell, opened: Date) {
            self.computerID = computerID; self.owner = owner; self.person = person
            self.run = run; self.shell = shell; self.opened = opened; touched = opened
        }
    }

    public static let limit = 64, perComputer = 16
    private var terminals: [UUID: Terminal] = [:]

    public init() {}

    /// Throws when there is no room for another shell on `computer`.
    public func checkRoom(on computer: UUID) throws {
        guard terminals.count < Self.limit,
              terminals.values.filter({ $0.computerID == computer && !$0.shell.exited }).count < Self.perComputer else {
            throw ComputerBridgeError("Too many terminal sessions. Close an unused session first.")
        }
    }

    /// Keeps a shell just opened; its ID is the shell's.
    @discardableResult
    public func add(_ shell: any ComputerShell, computer: UUID, owner: String, person: Bool, run: AnyObject, at date: Date) -> UUID {
        terminals[shell.id] = Terminal(computerID: computer, owner: owner, person: person, run: run, shell: shell, opened: date)
        return shell.id
    }

    /// The shell `id`, when `owner` opened it on `computer` as it runs now.
    public func owned(_ id: UUID?, by owner: String, on computer: UUID, run: AnyObject) throws -> (UUID, Terminal) {
        guard let id, let terminal = terminals[id], terminal.owner == owner, terminal.computerID == computer, terminal.run === run else {
            throw ComputerBridgeError("Terminal session is unavailable or belongs to another agent.")
        }
        return (id, terminal)
    }

    /// The shell `id`, whoever owns it, as when a client asks which computer one is on.
    public func terminal(_ id: UUID?) -> Terminal? { id.flatMap { terminals[$0] } }

    /// `owner`'s shells on `computer` that have not exited, by ID.
    public func open(of owner: String, on computer: UUID) -> [UUID: Terminal] {
        terminals.filter { $0.value.owner == owner && $0.value.computerID == computer && !$0.value.shell.exited }
    }

    /// `owner`'s shells on `computer`, oldest first, saying whether each runs a command.
    public func list(of owner: String, on computer: UUID) async -> [RemoteTerminal] {
        var listed: [RemoteTerminal] = []
        for (id, terminal) in terminals.filter({ $0.value.owner == owner && $0.value.computerID == computer })
            .sorted(by: { $0.value.opened < $1.value.opened }) {
            let exited = terminal.shell.exited
            let running = exited ? false : await terminal.shell.runsCommand()
            listed.append(RemoteTerminal(id: id, opened: terminal.opened, used: terminal.touched, running: running, exited: exited))
        }
        return listed
    }

    /// Forgets shells whose run ended, which `alive` says of each.
    public func prune(keeping alive: (Terminal) -> Bool) {
        terminals = terminals.filter { alive($0.value) }
    }

    public func close(_ id: UUID) async {
        await terminals.removeValue(forKey: id)?.shell.close()
    }

    /// Closes `owner`'s shells on `computer`, as when a bot loses it.
    public func revoke(owner: String, on computer: UUID) async {
        for (id, terminal) in terminals where terminal.owner == owner && terminal.computerID == computer {
            await close(id)
        }
    }

    /// Closes agents' shells left idle at their prompt, as `AgentTerminalSweep` decides, and forgets shells that
    /// exited ten minutes ago. Shells on a computer someone `watched` are kept.
    public func sweep(at now: Date, watched: (UUID) -> Bool) async {
        let forgotten = now.addingTimeInterval(-600)
        for (id, terminal) in terminals where terminal.shell.exited && terminal.touched <= forgotten {
            await close(id)
        }
        for (id, terminal) in terminals where AgentTerminalSweep.suspect(used: terminal.touched, person: terminal.person,
                                                                           watched: watched(terminal.computerID),
                                                                           exited: terminal.shell.exited, at: now) {
            let running = await terminal.shell.runsCommand()
            guard terminals[id] === terminal, !terminal.shell.exited, !watched(terminal.computerID),
                  AgentTerminalSweep.closes(used: terminal.touched, running: running, at: now) else { continue }
            await close(id)
        }
    }
}
