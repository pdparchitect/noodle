// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
@testable import NoodleCore
import NoodleRuntime
import SwiftUI
import XCTest
@testable import Noodle

/// A held call is decided in its popover, whose ⋯ menu decides several, and only when there is more to decide; its
/// sidebar row only names it.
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
        let popover = host(ApprovalPopover(store: store, group: group, approval: calls[0], all: all, isPresented: .constant(true)))
        _ = try await control("Approve", in: popover)
        _ = try await control("Decline", in: popover)
        _ = try await control("Decide several calls", in: popover)

        // A Hub's bot with one call waiting has nothing more to decide.
        store.approvals.canGrant = { _ in false }
        let one = AgentApprovalGroup(agent: lucky, approvals: [calls[0]])
        let alone = host(ApprovalPopover(store: store, group: one, approval: calls[0], all: [(agent: lucky, approval: calls[0])], isPresented: .constant(true)))
        _ = try await control("Approve", in: alone)
        XCTAssertFalse(hasControl("Decide several calls", in: alone))
    }
}
