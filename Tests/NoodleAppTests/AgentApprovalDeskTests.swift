import NoodleCore
import XCTest
@testable import Noodle

/// What the Approve and Decline menus do: decide several held calls, oldest first and one at a time, and approve a
/// bot's calls to one tool for a while.
@MainActor final class AgentApprovalDeskTests: XCTestCase {
    private final class Log {
        var decided: [(id: UUID, approve: Bool)] = []
        var running = 0
        var failing: Set<UUID> = []
    }

    private let oscar = AgentRecord(displayName: "Oscar"), nora = AgentRecord(displayName: "Nora")

    /// A desk whose decisions are logged, and fail for the calls `failing` names.
    private func makeDesk() -> (AgentApprovalDesk, Log) {
        let desk = AgentApprovalDesk(), log = Log()
        let agents = [oscar.id: oscar, nora.id: nora]
        desk.agent = { agents[$0] }
        desk.person = { "Petko" }
        desk.decide = { approval, _, approve in
            log.running += 1
            defer { log.running -= 1 }
            XCTAssertEqual(log.running, 1, "one decision at a time")
            await Task.yield()
            log.decided.append((approval.id, approve))
            if log.failing.contains(approval.id) { throw AgentApprovalError("The service is down.") }
            var decided = approval
            decided.state = approve ? .done : .declined
            return decided
        }
        return (desk, log)
    }

    private func held(_ tool: String, at second: TimeInterval, state: AgentApproval.State = .pending) -> AgentApproval {
        AgentApproval(conversationID: nil, provider: "workspace", providerTitle: "Workspace", tool: tool, input: "{}", reason: "r",
                      state: state, createdAt: Date(timeIntervalSince1970: 1_800_000_000 + second))
    }

    func testDecidingSeveralGoesOldestFirstOneAtATimeAndReportsFailuresOnce() async {
        let (desk, log) = makeDesk()
        let first = held("suspend", at: 1), second = held("suspend", at: 2), third = held("delete", at: 3)
        let done = held("suspend", at: 0, state: .done)
        desk.reload([oscar.id: [first, second, third, done]])
        log.failing = [second.id]
        let error = await desk.settleAll([(oscar, third), (oscar, done), (oscar, second), (oscar, first)], approve: true)
        XCTAssertEqual(log.decided.map(\.id), [first.id, second.id, third.id], "oldest first, and one already decided is skipped")
        XCTAssertEqual(log.decided.map(\.approve), [true, true, true])
        XCTAssertEqual(error, "1 of 3 could not be approved: The service is down.")
        XCTAssertTrue(desk.deciding.isEmpty)
        XCTAssertEqual(desk.pending([oscar]).map(\.approval.id), [second.id])
    }

    func testDecliningAGroupDeclinesOnlyThatBotsCallsToThatTool() async throws {
        let (desk, log) = makeDesk()
        let first = held("suspend", at: 1), other = held("delete", at: 2), second = held("suspend", at: 3), elsewhere = held("suspend", at: 4)
        desk.reload([oscar.id: [first, other, second], nora.id: [elsewhere]])
        let group = try XCTUnwrap(desk.groups([oscar, nora]).first)
        XCTAssertEqual(group.approvals.map(\.id), [first.id, second.id])
        let error = await desk.settleAll(group.approvals.map { (agent: group.agent, approval: $0) }, approve: false)
        XCTAssertNil(error)
        XCTAssertEqual(log.decided.map(\.id), [first.id, second.id])
        XCTAssertEqual(log.decided.map(\.approve), [false, false])
        XCTAssertEqual(Set(desk.pending([oscar, nora]).map(\.approval.id)), [other.id, elsewhere.id])
    }

    func testApprovingForAWhileApprovesTheWaitingCallsToThatToolAndKeepsAGrantUntilStopped() async throws {
        let (desk, log) = makeDesk()
        let first = held("suspend", at: 1), other = held("delete", at: 2), second = held("suspend", at: 3), elsewhere = held("suspend", at: 4)
        desk.reload([oscar.id: [first, other, second], nora.id: [elsewhere]])
        let group = try XCTUnwrap(desk.groups([oscar, nora]).first { $0.agent.id == oscar.id && $0.tool == "suspend" })
        let error = await desk.allow(group, for: .hour)
        XCTAssertNil(error)
        XCTAssertEqual(log.decided.map(\.id), [first.id, second.id])
        XCTAssertEqual(log.decided.map(\.approve), [true, true])
        let grant = try XCTUnwrap(desk.grant(of: oscar.id, provider: "workspace", tool: "suspend"))
        XCTAssertEqual(grant.grantedBy, "Petko")
        XCTAssertEqual(grant.until.timeIntervalSinceNow, 60 * 60, accuracy: 60)
        XCTAssertEqual(desk.grants.matching(agent: oscar.id, provider: "workspace", tool: "suspend")?.id, grant.id,
                       "the tool broker reads the same grant")
        XCTAssertNil(desk.grant(of: oscar.id, provider: "workspace", tool: "delete"))
        XCTAssertNil(desk.grant(of: nora.id, provider: "workspace", tool: "suspend"))
        desk.revoke(grant)
        XCTAssertNil(desk.grant(of: oscar.id, provider: "workspace", tool: "suspend"))
        XCTAssertNil(desk.grants.matching(agent: oscar.id, provider: "workspace", tool: "suspend"))
    }

    /// The owner's phone names a call that waits; the bot and tool approved are that call's. It lists what runs, is told of
    /// each change, and stops it.
    func testADeviceApprovesTheToolOfACallThatWaitsForAWhileAndStopsIt() async throws {
        let (desk, log) = makeDesk()
        let first = held("suspend", at: 1), other = held("delete", at: 2), second = held("suspend", at: 3)
        desk.reload([oscar.id: [first, other, second]])
        let granting = desk.granting
        XCTAssertEqual(granting.running(oscar.id), [])
        try await granting.allow(second.id, oscar.id, 90 * 60)
        XCTAssertEqual(log.decided.map(\.id), [first.id, second.id])
        XCTAssertEqual(desk.pending([oscar]).map(\.approval.id), [other.id])
        let grant = try XCTUnwrap(granting.running(oscar.id)?.first)
        XCTAssertEqual([grant.provider, grant.providerTitle, grant.tool, grant.grantedBy], ["workspace", "Workspace", "suspend", "Petko"])
        XCTAssertEqual(grant.until.timeIntervalSinceNow, 90 * 60, accuracy: 60)
        XCTAssertEqual(desk.grants.matching(agent: oscar.id, provider: "workspace", tool: "suspend")?.id, grant.id)
        XCTAssertEqual(granting.running(nora.id), [])

        var changed: [UUID] = []
        desk.onAgentChanged = { changed.append($0) }
        granting.stop(grant.id, nora.id)
        XCTAssertEqual(granting.running(oscar.id)?.count, 1, "another bot's is left alone")
        granting.stop(grant.id, oscar.id)
        granting.stop(grant.id, oscar.id)
        XCTAssertEqual(granting.running(oscar.id), [])
        XCTAssertNil(desk.grants.matching(agent: oscar.id, provider: "workspace", tool: "suspend"))
        XCTAssertEqual(changed, [oscar.id], "devices list the bot again, once")
    }

    func testADeviceApprovesNothingForAWhileWithoutACallThatWaits() async throws {
        let (desk, log) = makeDesk()
        let done = held("suspend", at: 1, state: .done), waiting = held("delete", at: 2)
        desk.reload([oscar.id: [done, waiting]])
        for (id, agent) in [(done.id, oscar.id), (UUID(), oscar.id), (waiting.id, nora.id), (waiting.id, UUID())] {
            do {
                try await desk.granting.allow(id, agent, 3600)
                XCTFail("approved without a call that waits")
            } catch {}
        }
        desk.canGrant = { _ in false }
        XCTAssertNil(desk.granting.running(oscar.id), "a Hub holds this bot's calls")
        do {
            try await desk.granting.allow(waiting.id, oscar.id, 3600)
            XCTFail("approved for a bot whose calls a Hub holds")
        } catch {}
        XCTAssertTrue(log.decided.isEmpty)
        XCTAssertTrue(desk.activeGrants.isEmpty)
    }

    /// A Hub holds the calls of a bot it runs, where this Mac's grants cannot run them.
    func testABotWhoseCallsAHubHoldsIsNotApprovedForAWhile() async throws {
        let (desk, log) = makeDesk()
        desk.canGrant = { _ in false }
        desk.reload([oscar.id: [held("suspend", at: 1)]])
        let group = try XCTUnwrap(desk.groups([oscar]).first)
        _ = await desk.allow(group, for: .hour)
        XCTAssertTrue(log.decided.isEmpty)
        XCTAssertTrue(desk.activeGrants.isEmpty)
        XCTAssertNil(desk.grants.matching(agent: oscar.id, provider: "workspace", tool: "suspend"))
    }

    /// A call that ran under a grant is reported once it ended, so Pion can log it, but its bot already has the result
    /// and is not woken as for a decision.
    func testACallThatRanUnderAGrantIsReportedOnceItEnded() {
        let (desk, _) = makeDesk()
        var autoApproved: [UUID] = [], decided: [UUID] = []
        desk.onAutoApproved = { approval, _ in autoApproved.append(approval.id) }
        desk.onDecided = { approval, _ in decided.append(approval.id) }
        let until = Date().addingTimeInterval(15 * 60)
        let earlier = AgentApproval(conversationID: nil, provider: "workspace", providerTitle: "Workspace", tool: "suspend", input: "{}",
                                    reason: "r", state: .done, decidedBy: "Petko", createdAt: Date(), grantedUntil: until)
        var call = AgentApproval(conversationID: nil, provider: "workspace", providerTitle: "Workspace", tool: "suspend", input: "{}",
                                 reason: "r", state: .running, decidedBy: "Petko", createdAt: Date(), grantedUntil: until)
        desk.reload([oscar.id: [earlier]])
        desk.reload([earlier, call], of: oscar.id)
        XCTAssertTrue(autoApproved.isEmpty, "neither one listed when the app started nor one still running")
        call.state = .done
        desk.reload([earlier, call], of: oscar.id)
        desk.reload([earlier, call], of: oscar.id)
        XCTAssertEqual(autoApproved, [call.id])
        XCTAssertTrue(decided.isEmpty)
    }

    /// A row shows the call's first value as plain text on one line, so a bot's Markdown heading or code fence at the
    /// top does not show as markup.
    func testTheRowShowsTheFirstValueAsPlainText() {
        func argument(_ body: String) -> String? {
            let input = String(decoding: try! JSONSerialization.data(withJSONObject: ["body": body]), as: UTF8.self)
            return ApprovalText.argument(AgentApproval(conversationID: nil, provider: "linear", providerTitle: "Linear",
                                                       tool: "save_issue", input: input, reason: "r", createdAt: Date()))
        }
        XCTAssertEqual(argument("## Summary\n\nThe **monorepo** needs `ENG-604`"), "Summary The monorepo needs ENG-604")
        XCTAssertEqual(argument("```\nterraform plan\n```\nThen apply"), "terraform plan Then apply")
        XCTAssertNil(argument("  "))
    }
}
