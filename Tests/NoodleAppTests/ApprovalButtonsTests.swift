import AppKit
import NoodleCore
import SwiftUI
import XCTest
@testable import Noodle

/// A held call is decided in its popover, whose Approve and Decline carry the menus for deciding several; its sidebar
/// row only names it.
@MainActor final class ApprovalButtonsTests: HiddenViewTests {
    private final class Host: AgentApprovalHost {
        let approvals = AgentApprovalDesk()
        func taskAvatar(_ agent: AgentRecord) -> AnyView { AnyView(Color.gray.frame(width: 22, height: 22)) }
        func openConversation(for approval: AgentApproval, of agentID: UUID) {}
    }

    func testTheRowOnlyNamesTheCallAndThePopoverDecidesIt() async throws {
        let store = Host(), lucky = AgentRecord(displayName: "Lucky Starling")
        let calls = (0..<2).map { _ in
            AgentApproval(conversationID: nil, provider: "linear", providerTitle: "Linear", tool: "save_issue",
                          input: #"{"title":"Fix it"}"#, reason: "r", createdAt: Date())
        }
        store.approvals.agent = { $0 == lucky.id ? lucky : nil }
        store.approvals.reload(calls, of: lucky.id)

        let sidebar = host(SidebarApprovals(store: store, agents: [lucky], inList: false))
        _ = try await control("Lucky Starling · Linear", in: sidebar)
        XCTAssertFalse(hasControl("Approve", in: sidebar))
        XCTAssertFalse(hasControl("Decline", in: sidebar))

        let group = try XCTUnwrap(store.approvals.groups([lucky]).first)
        let all = calls.map { (agent: lucky, approval: $0) }
        let popover = host(ApprovalPopover(store: store, group: group, approval: calls[0], all: all) {})
        _ = try await control("Approve", in: popover)
        _ = try await control("Decline", in: popover)
    }
}
