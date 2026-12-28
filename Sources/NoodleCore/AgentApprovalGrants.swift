// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The person's approval of one bot's calls to one tool for a while: until it ends, such a call runs at once instead of
/// waiting, and is recorded as approved by them. Only the person makes one, in the app's own window or on a device of
/// theirs the app serves, and it is kept in the app's memory alone, never in a file a bot could write, so quitting the app
/// ends every grant.
public struct AgentApprovalGrant: Hashable, Identifiable, Sendable {
    public let id: UUID
    public let agentID: UUID
    /// The tool provider, as bots name it and `AgentApproval.provider` records it.
    public let provider: String
    /// The provider as the person knows it, for their devices; empty when not known.
    public let providerTitle: String
    public let tool: String
    /// Who approved, recorded as each call's `decidedBy`.
    public let grantedBy: String
    public let until: Date

    public init(id: UUID = UUID(), agentID: UUID, provider: String, providerTitle: String = "", tool: String, grantedBy: String, until: Date) {
        self.id = id; self.agentID = agentID; self.provider = provider; self.providerTitle = providerTitle; self.tool = tool
        self.grantedBy = grantedBy; self.until = until
    }

    public func covers(agent: UUID, provider: String, tool: String, at now: Date) -> Bool {
        agentID == agent && self.provider == provider && self.tool == tool && now < until
    }
}

/// What the devices an app serves may do about its grants, through the hub on its Mac. Whether a call may run under one is
/// still only the app's tool broker's to say.
@MainActor public struct AgentApprovalGranting {
    /// A bot's running grants, the first to end first. Nil for a bot whose calls the app cannot approve for a while.
    public let running: (_ agent: UUID) -> [AgentApprovalGrant]?
    /// Approves the calls of the bot to the tool the held call `approval` is to, for `seconds`.
    public let allow: (_ approval: UUID, _ agent: UUID, _ seconds: TimeInterval) async throws -> Void
    /// Stops one; nothing when it had ended.
    public let stop: (_ grant: UUID, _ agent: UUID) -> Void

    public init(running: @escaping (_ agent: UUID) -> [AgentApprovalGrant]?,
                allow: @escaping (_ approval: UUID, _ agent: UUID, _ seconds: TimeInterval) async throws -> Void,
                stop: @escaping (_ grant: UUID, _ agent: UUID) -> Void) {
        self.running = running
        self.allow = allow
        self.stop = stop
    }
}

/// How long the person approves a bot's calls to a tool for.
public enum AgentApprovalGrantLength: CaseIterable, Sendable {
    case quarterHour, hour, fourHours, restOfToday

    /// When a grant made at `now` ends; the rest of today ends at the next local midnight.
    public func until(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .quarterHour: now.addingTimeInterval(15 * 60)
        case .hour: now.addingTimeInterval(60 * 60)
        case .fourHours: now.addingTimeInterval(4 * 60 * 60)
        case .restOfToday:
            calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(24 * 60 * 60)
        }
    }
}

/// The grants the person made, which the app's tool broker reads on every destructive call. Each one starting, ending
/// and being stopped is written to the access log.
public final class AgentApprovalGrants: @unchecked Sendable {
    private let lock = NSLock()
    private var grants: [AgentApprovalGrant] = []
    /// How long each grant was made for, in minutes, for the log.
    private var lengths: [UUID: Int] = [:]

    public init() {}

    /// Approves the bot's calls to the tool until `until`, in place of any grant it already had for them.
    @discardableResult
    public func grant(agent: UUID, provider: String, providerTitle: String = "", tool: String, by person: String, until: Date,
                      now: Date = Date()) -> AgentApprovalGrant {
        let grant = AgentApprovalGrant(agentID: agent, provider: provider, providerTitle: providerTitle, tool: tool, grantedBy: person, until: until)
        let minutes = Int((until.timeIntervalSince(now) / 60).rounded())
        lock.withLock {
            _ = take { $0.agentID == agent && $0.provider == provider && $0.tool == tool }
            grants.append(grant)
            lengths[grant.id] = minutes
        }
        AccessLog.grantStarted(grant, minutes: minutes)
        return grant
    }

    public func revoke(_ id: UUID) {
        for ended in lock.withLock({ take { $0.id == id } }) { AccessLog.grantEnded(ended.grant, minutes: ended.minutes, reason: .revoked) }
    }

    /// Ends every grant of a bot, as when it is archived or deleted.
    public func revokeAll(agent: UUID) {
        for ended in lock.withLock({ take { $0.agentID == agent } }) {
            AccessLog.grantEnded(ended.grant, minutes: ended.minutes, reason: .botRemoved)
        }
    }

    /// Those still running; the ones that ended are forgotten.
    public func active(now: Date = Date()) -> [AgentApprovalGrant] {
        let (ended, running) = lock.withLock { (take { $0.until <= now }, grants) }
        for grant in ended { AccessLog.grantEnded(grant.grant, minutes: grant.minutes, reason: nil) }
        return running
    }

    public func matching(agent: UUID, provider: String, tool: String, now: Date = Date()) -> AgentApprovalGrant? {
        lock.withLock { grants.first { $0.covers(agent: agent, provider: provider, tool: tool, at: now) } }
    }

    /// Removes the grants that match, with how long each was for. Called with the lock held.
    private func take(_ matches: (AgentApprovalGrant) -> Bool) -> [(grant: AgentApprovalGrant, minutes: Int)] {
        let taken = grants.filter(matches)
        grants.removeAll(where: matches)
        return taken.map { (grant: $0, minutes: lengths.removeValue(forKey: $0.id) ?? 0) }
    }
}
