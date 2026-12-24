import Foundation
import NoodleCore
import Observation

/// The bots' held calls, as the sidebar and notifications show them, and the person's decisions on them. The app
/// says how a decision is carried out: on this Mac through its tool broker, or by the Hub that holds the call.
@MainActor @Observable final class AgentApprovalDesk {
    private(set) var byAgent: [UUID: [AgentApproval]] = [:]
    /// Those being decided, so a second click cannot decide one again.
    private(set) var deciding: Set<UUID> = []
    /// Pending ones the person has been told of, so a reload does not tell them again.
    @ObservationIgnored private var announced: Set<UUID> = []
    @ObservationIgnored private var loaded = false

    /// Carries out a decision and returns the approval as it ended.
    @ObservationIgnored var decide: (AgentApproval, AgentRecord, Bool) async throws -> AgentApproval = { approval, _, _ in approval }
    /// Removes the system notification for a call that is being settled or was decided elsewhere.
    @ObservationIgnored var withdrawNotification: (UUID) -> Void = { _ in }
    /// A newly held call, for a notification.
    @ObservationIgnored var onPending: (AgentApproval, AgentRecord) -> Void = { _, _ in }
    /// A decided one, so its bot hears the outcome.
    @ObservationIgnored var onDecided: (AgentApproval, AgentRecord) -> Void = { _, _ in }
    /// One its bot took back while it waited.
    @ObservationIgnored var onWithdrawn: (AgentApproval, AgentRecord) -> Void = { _, _ in }
    /// How many wait changed, for the Dock badge.
    @ObservationIgnored var onCountChanged: () -> Void = {}
    /// A bot's changed, so the owner's devices this Mac serves list them again.
    @ObservationIgnored var onAgentChanged: (UUID) -> Void = { _ in }
    @ObservationIgnored var onError: (String) -> Void = { _ in }
    @ObservationIgnored var agent: (UUID) -> AgentRecord? = { _ in nil }
    /// A bot's held calls as kept now.
    @ObservationIgnored var load: (UUID) -> [AgentApproval] = { _ in [] }

    /// The person's approvals of a bot's calls to one tool for a while, which the app's tool broker reads.
    let grants: AgentApprovalGrants
    /// Those running, for the Approve menu.
    private(set) var activeGrants: [AgentApprovalGrant] = []
    @ObservationIgnored private var grantsEnd: Task<Void, Never>?
    /// Whether this Mac can approve a bot's calls for a while: not one a Hub runs, which holds its calls there.
    @ObservationIgnored var canGrant: (UUID) -> Bool = { _ in true }
    /// Who is deciding, recorded with each call a grant runs.
    @ObservationIgnored var person: () -> String = { "" }
    /// A call that ran under a grant has ended. Its bot already has the result, so it is not woken as for a decision.
    @ObservationIgnored var onAutoApproved: (AgentApproval, AgentRecord) -> Void = { _, _ in }

    init(grants: AgentApprovalGrants = AgentApprovalGrants()) {
        self.grants = grants
    }

    /// A bot held a call, or one of its calls changed elsewhere.
    func reload(agent id: UUID) { reload(load(id), of: id) }

    /// Every bot's, as when the app starts. Those already waiting were announced when they were held.
    func reload(_ approvals: [UUID: [AgentApproval]]) {
        let first = !loaded
        loaded = true
        for (id, list) in approvals { apply(list, of: id, announce: !first) }
        for id in byAgent.keys where approvals[id] == nil { byAgent[id] = nil }
        onCountChanged()
    }

    /// One bot's, as when it held a call or a Hub listed them.
    func reload(_ approvals: [AgentApproval], of agentID: UUID) {
        apply(approvals, of: agentID, announce: loaded)
        onCountChanged()
        onAgentChanged(agentID)
    }

    private func apply(_ approvals: [AgentApproval], of agentID: UUID, announce: Bool) {
        let before = byAgent[agentID] ?? []
        if byAgent[agentID] != approvals { byAgent[agentID] = approvals.isEmpty ? nil : approvals }
        if announce, let agent = agent(agentID) {
            for approval in approvals where approval.grantedUntil != nil && approval.state.isFinished
                && before.first(where: { $0.id == approval.id })?.state.isFinished != true {
                onAutoApproved(approval, agent)
            }
            for approval in approvals where approval.state == .withdrawn && before.first(where: { $0.id == approval.id })?.state == .pending {
                onWithdrawn(approval, agent)
            }
        }
        for approval in approvals where approval.state == .pending && announced.insert(approval.id).inserted && announce {
            if let agent = agent(agentID) { onPending(approval, agent) }
        }
        let pending = Set(approvals.filter { $0.state == .pending }.map(\.id))
        for approval in approvals where !pending.contains(approval.id) && announced.remove(approval.id) != nil {
            withdrawNotification(approval.id)
        }
    }

    /// Waiting ones, oldest first, of the bots `agents` lists.
    func pending(_ agents: [AgentRecord]) -> [(agent: AgentRecord, approval: AgentApproval)] {
        AgentApproval.pendingList(agents.compactMap { agent in byAgent[agent.id].map { (agent: agent, approvals: $0) } })
    }

    /// Waiting ones of the bots `agents` lists, one bot's calls to one tool together.
    func groups(_ agents: [AgentRecord]) -> [AgentApprovalGroup] {
        AgentApproval.pendingGroups(agents.compactMap { agent in byAgent[agent.id].map { (agent: agent, approvals: $0) } })
    }

    /// `groups` of the calls `holds` keeps, such as those in the shown space, and how many it leaves out.
    func groups(_ agents: [AgentRecord], holds: (AgentApproval, UUID) -> Bool) -> (shown: [AgentApprovalGroup], elsewhere: Int) {
        let shown = AgentApproval.pendingGroups(agents.compactMap { agent in
            byAgent[agent.id].map { approvals in (agent: agent, approvals: approvals.filter { holds($0, agent.id) }) }
        })
        return (shown, pending(agents).count - shown.reduce(0) { $0 + $1.approvals.count })
    }

    var pendingCount: Int { byAgent.values.reduce(0) { $0 + $1.filter { $0.state == .pending }.count } }

    /// A decision from a notification's button.
    func decide(_ id: UUID, of agentID: UUID, approve: Bool) {
        Task {
            do { try await settle(id, of: agentID, approve: approve) } catch { onError(error.localizedDescription) }
        }
    }

    func decide(_ approval: AgentApproval, of agent: AgentRecord, approve: Bool) {
        decide(approval.id, of: agent.id, approve: approve)
    }

    /// Carries out a decision, from this Mac or from a device it serves, and returns how the call ended.
    @discardableResult
    func settle(_ id: UUID, of agentID: UUID, approve: Bool) async throws -> AgentApproval {
        guard deciding.insert(id).inserted else { throw AgentApprovalError("This approval is being decided.") }
        defer { deciding.remove(id) }
        return try await carryOut(id, of: agentID, approve: approve)
    }

    /// Several decisions from the Approve or Decline menu.
    func decideAll(_ calls: [(agent: AgentRecord, approval: AgentApproval)], approve: Bool) {
        Task {
            if let error = await settleAll(calls, approve: approve) { onError(error) }
        }
    }

    /// Decides several, oldest first and one at a time, each as it would be on its own, so its bot hears of it; one
    /// decided meanwhile is skipped. Returns what to tell the person when some could not be decided.
    func settleAll(_ calls: [(agent: AgentRecord, approval: AgentApproval)], approve: Bool) async -> String? {
        let calls = calls.sorted { $0.approval.createdAt < $1.approval.createdAt }.filter { deciding.insert($0.approval.id).inserted }
        var failures: [String] = [], decided = 0
        for call in calls {
            defer { deciding.remove(call.approval.id) }
            guard byAgent[call.agent.id]?.contains(where: { $0.id == call.approval.id && $0.state == .pending }) == true else { continue }
            decided += 1
            do { _ = try await carryOut(call.approval.id, of: call.agent.id, approve: approve) }
            catch { failures.append(error.localizedDescription) }
        }
        guard let first = failures.first else { return nil }
        return "\(failures.count) of \(decided) could not be \(approve ? "approved" : "declined"): \(first)"
    }

    /// The bot's running grant for the tool, if any.
    func grant(of agentID: UUID, provider: String, tool: String) -> AgentApprovalGrant? {
        activeGrants.first { $0.covers(agent: agentID, provider: provider, tool: tool, at: Date()) }
    }

    /// Approving a group's bot's calls to its tool for a while, from the Approve menu.
    func startAllowing(_ group: AgentApprovalGroup, for length: AgentApprovalGrantLength) {
        Task {
            if let error = await allow(group, for: length) { onError(error) }
        }
    }

    /// Approves the group's bot's calls to its tool until `length` ends: those waiting now, oldest first, and new ones
    /// as the bot makes them.
    func allow(_ group: AgentApprovalGroup, for length: AgentApprovalGrantLength) async -> String? {
        guard canGrant(group.agent.id) else { return nil }
        let now = Date()
        grants.grant(agent: group.agent.id, provider: group.provider, tool: group.tool, by: person(), until: length.until(from: now), now: now)
        refreshGrants()
        let waiting = pending([group.agent]).filter { $0.approval.provider == group.provider && $0.approval.tool == group.tool }
        return await settleAll(waiting, approve: true)
    }

    /// Stop Auto-Approving: the bot's next call to the tool waits for the person again.
    func revoke(_ grant: AgentApprovalGrant) {
        grants.revoke(grant.id)
        refreshGrants()
    }

    /// A bot archived or deleted keeps no grant.
    func endGrants(of agentID: UUID) {
        grants.revokeAll(agent: agentID)
        refreshGrants()
    }

    /// Lists the running grants again, and again when the next one ends, so the Approve menu offers lengths once more.
    private func refreshGrants() {
        activeGrants = grants.active()
        grantsEnd?.cancel()
        guard let next = activeGrants.map(\.until).min() else { return }
        grantsEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.refreshGrants()
        }
    }

    private func carryOut(_ id: UUID, of agentID: UUID, approve: Bool) async throws -> AgentApproval {
        guard let agent = agent(agentID) else { throw AgentApprovalError("There is no such bot.") }
        guard let approval = (byAgent[agentID] ?? load(agentID)).first(where: { $0.id == id }), approval.state == .pending else {
            throw AgentApprovalError("This approval was already decided.")
        }
        withdrawNotification(id)
        let decided = try await decide(approval, agent, approve)
        AccessLog.decided(decided, approved: approve, bot: agent.id, name: agent.displayName)
        var list = byAgent[agentID] ?? load(agentID)
        if let index = list.firstIndex(where: { $0.id == decided.id }) { list[index] = decided }
        reload(list, of: agentID)
        onDecided(decided, agent)
        return decided
    }
}
