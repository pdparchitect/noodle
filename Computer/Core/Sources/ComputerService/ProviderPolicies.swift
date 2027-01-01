// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation

extension ComputerRequest {
    /// A live view keeps the computer running. Bots can still use their own terminals and transfer files.
    public func checkLiveView(watched: @autoclosure () -> Bool) throws {
        if operation == .stop, watched() {
            throw ComputerBridgeError("A person is using this computer right now. Try again when they're done.")
        }
    }
}

/// Computers an agent started and then left running unused. Each is reported once per idle
/// stretch to the app whose agent started it, so the agent can be asked to stop it. One that came
/// up running with no agent behind it is reported to the agents it is assigned to. Computers a
/// person starts are never reported.
public struct ComputerIdleWatch {
    public static let running: TimeInterval = 30 * 60, unused: TimeInterval = 15 * 60
    public struct Running {
        public var name: String
        public var watched: Bool
        public init(name: String, watched: Bool) { self.name = name; self.watched = watched }
    }
    /// `caller` is nil for a computer no agent started, which any app may hear of for its assigned agents.
    private struct Use { var caller: String?; var agentID: UUID?; var started: Date; var used: Date; var reported = false }
    private var uses: [UUID: Use] = [:]

    public init() {}

    public mutating func started(_ computer: UUID, caller: String, agentID: UUID?, at date: Date) {
        uses[computer] = Use(caller: caller, agentID: agentID, started: date, used: date)
    }
    /// A computer running with no agent behind it, as Windows once it installed, or one still running after its
    /// provider restarted. An agent's own start, before or after, is the one told.
    public mutating func cameUp(_ computer: UUID, at date: Date) {
        if uses[computer] == nil { uses[computer] = Use(caller: nil, agentID: nil, started: date, used: date) }
    }
    /// Use by anyone counts, and starts a new stretch.
    public mutating func used(_ computer: UUID, at date: Date) {
        uses[computer]?.used = date
        uses[computer]?.reported = false
    }
    public mutating func stopped(_ computer: UUID) { uses[computer] = nil }
    /// `running` is nil for a computer that is not running; seen so, it is forgotten.
    public mutating func due(for caller: String, at now: Date, running: (UUID) -> Running?) -> [ComputerIdleNotice] {
        var due: [ComputerIdleNotice] = []
        for (computer, use) in uses.sorted(by: { $0.value.started < $1.value.started }) {
            guard let state = running(computer) else { uses[computer] = nil; continue }
            if state.watched { used(computer, at: now); continue }
            guard use.caller == nil || use.caller == caller, !use.reported, now.timeIntervalSince(use.started) >= Self.running,
                  now.timeIntervalSince(use.used) >= Self.unused else { continue }
            uses[computer]?.reported = true
            let minutes = { (since: Date) in Int(now.timeIntervalSince(since) / 60) }
            due.append(ComputerIdleNotice(computerID: computer, agentID: use.agentID, note: "\(state.name) has been running for \(minutes(use.started)) minutes and nothing has used it for \(minutes(use.used)). If you no longer need it, stop it; its files stay.",
                                          assigned: use.caller == nil ? true : nil))
        }
        return due
    }
}

/// Agents' shells nobody closes: their bot ended, or lost their IDs when its session restarted or
/// its sign-in expired. Left open they fill the computer's terminal limit. A shell idle at its
/// prompt that no call has used for half an hour is closed; one running a command is kept however
/// long it runs. Where a computer cannot tell whether a command runs, a shell is kept six hours.
/// The person's own terminals, and any on a computer someone is watching, are never closed.
public enum AgentTerminalSweep {
    public static let idle: TimeInterval = 30 * 60, uncertain: TimeInterval = 6 * 60 * 60

    /// Whether to ask the computer if a command runs in the shell.
    public static func suspect(used: Date, person: Bool, watched: Bool, exited: Bool, at now: Date) -> Bool {
        !person && !watched && !exited && now.timeIntervalSince(used) >= idle
    }
    /// `running` is nil where the computer cannot tell.
    public static func closes(used: Date, running: Bool?, at now: Date) -> Bool {
        switch running {
        case true?: false
        case false?: now.timeIntervalSince(used) >= idle
        case nil: now.timeIntervalSince(used) >= uncertain
        }
    }
}
