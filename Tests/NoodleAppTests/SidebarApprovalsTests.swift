// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleCore
import NoodleRuntime
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class SidebarApprovalsTests: HiddenViewTests {
    private final class Host: AgentApprovalHost {
        let approvals = AgentApprovalDesk()
        func taskAvatar(_ agent: AgentRecord) -> AnyView { AnyView(Color.gray.frame(width: 22, height: 22)) }
        func openConversation(for approval: AgentApproval, of agentID: UUID) {}
    }

    /// What a row does: opens its call, until the popover closes itself.
    private struct Opened: View {
        let store: Host, agent: AgentRecord, approval: AgentApproval
        @State private var isPresented = false

        var body: some View {
            Color.clear.frame(width: 320, height: 400)
                .onAppear { isPresented = true }
                .popover(isPresented: $isPresented) {
                    ApprovalPopover(store: store, group: AgentApproval.pendingGroups([(agent: agent, approvals: [approval])])[0],
                                    approval: approval, all: [(agent: agent, approval: approval)], isPresented: $isPresented)
                }
        }
    }

    /// Calls held outside the shown space are counted on a line that leaves it for All, even when the space has none of its
    /// own, as they expire. An app without spaces, such as Pion, lists every call and shows no such line.
    func testCallsHeldInOtherSpacesAreCounted() async throws {
        let oscar = AgentRecord(displayName: "Oscar"), store = Host()
        store.approvals.reload(["create_issue", "close_issue"].map { tool in
            AgentApproval(conversationID: nil, provider: "tracker", providerTitle: "Tracker", tool: tool, input: "{}",
                          reason: "r", createdAt: Date())
        }, of: oscar.id)
        var left = 0
        let none = host(SidebarApprovals(store: store, agents: [oscar], inList: false, holds: { _, _ in false }, showAllSpaces: { left += 1 }))
        press(try await control("2 more in other spaces", in: none))
        try await wait { left == 1 }
        XCTAssertFalse(hasControl("Oscar · Tracker", in: none))

        let one = host(SidebarApprovals(store: store, agents: [oscar], inList: false, holds: { call, _ in call.tool == "create_issue" }))
        _ = try await control("1 more in another space", in: one)
        _ = try await control("Oscar · Tracker", in: one)

        let all = host(SidebarApprovals(store: store, agents: [oscar], inList: false))
        _ = try await control("Oscar · Tracker", in: all)
        XCTAssertFalse(hasControl("1 more in another space", in: all))
    }

    /// A Return meant for the message field, or typed before the call was read, never approves it: neither while it is open
    /// nor after, as AppKit keeps a closed popover's window.
    func testReturnNeverApproves() async throws {
        let oscar = AgentRecord(displayName: "Oscar"), store = Host()
        var decisions = 0, errors: [String] = []
        store.approvals.agent = { $0 == oscar.id ? oscar : nil }
        store.approvals.person = { "Ada" }
        store.approvals.onError = { errors.append($0) }
        store.approvals.decide = { approval, _, approve in
            decisions += 1
            var decided = approval
            decided.state = approve ? .done : .declined
            return decided
        }
        let call = AgentApproval(conversationID: nil, provider: "tracker", providerTitle: "Tracker", tool: "create_issue", input: "{}",
                                 reason: "To file it", state: .pending, createdAt: Date())
        store.approvals.reload([oscar.id: [call]])
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let window = try XCTUnwrap(host(Opened(store: store, agent: oscar, approval: call)).window)
        // A popover only opens from a window that is shown; this one is clear.
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        var popover: NSWindow?
        try await wait {
            popover = NSApp.windows.first { $0 !== window && !before.contains(ObjectIdentifier($0)) && $0.isVisible }
            return popover != nil
        }
        let shown = try XCTUnwrap(popover), content = try XCTUnwrap(shown.contentView)
        shown.alphaValue = 0
        let returnKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: shown.windowNumber, context: nil, characters: "\r",
                                                       charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        let closing = try await control("Open Conversation", in: content)
        XCTAssertFalse(shown.performKeyEquivalent(with: returnKey), "Return approves the open call")
        press(closing)
        try await wait { !shown.isVisible }
        XCTAssertFalse(shown.performKeyEquivalent(with: returnKey), "Return is still the popover's")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(decisions, 0)
        XCTAssertEqual(errors, [])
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

    /// A banner on the Mac has four lines, and Approve without being opened up.
    func testABannerHasApproveOnlyWhereItShowsTheWholeCall() {
        func shows(_ input: [String: String]) -> Bool {
            let input = String(decoding: try! JSONSerialization.data(withJSONObject: input, options: .sortedKeys), as: UTF8.self)
            let notice = AgentApproval(conversationID: nil, provider: "linear", providerTitle: "Linear", tool: "create_issue", input: input,
                                       reason: String(repeating: "Because. ", count: 20), createdAt: Date()).notice(from: "Alfred")
            XCTAssertTrue(notice.canApprove, "Short enough for a phone")
            return AgentNotifications.showsWhole(notice.call)
        }
        XCTAssertTrue(shows([:]))
        XCTAssertTrue(shows(["id": "NOO-412", "title": "Tidy the sidebar"]))
        XCTAssertFalse(shows(["assignee": "Ada Lovelace", "body": "The sidebar jumps when a bot starts to work, please look", "title": "Tidy"]))
        XCTAssertFalse(shows(["title": String(repeating: "W", count: 60)]), "Wide letters")
    }

    /// Nobody approves several calls at once that the sidebar cuts short or folds.
    func testSeveralCallsAreApprovedTogetherOnlyWhereTheSidebarShowsEachInFull() {
        func call(_ input: String) -> AgentApproval {
            AgentApproval(conversationID: nil, provider: "linear", providerTitle: "Linear", tool: "delete_comment", input: input, reason: "r", createdAt: Date())
        }
        let short = (1...2).map { call(#"{"id":"NOO-\#($0)"}"#) }
        XCTAssertTrue(ApprovalText.canApproveTogether(short, of: 2))
        XCTAssertFalse(ApprovalText.canApproveTogether(short, of: AgentApprovalDesk.collapsedCount + 1), "Some are folded")
        XCTAssertFalse(ApprovalText.canApproveTogether(short + [call(#"{"body":"One","id":"2"}"#)], of: 3), "One row leaves a value out")
    }
}
