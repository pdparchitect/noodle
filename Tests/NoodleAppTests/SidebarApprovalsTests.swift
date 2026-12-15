import AppKit
import NoodleCore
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

    /// AppKit keeps a closed popover's window, and its default button with it: a Return meant for the message field
    /// decided the call again, or approved one whose popover was closed without deciding.
    func testAClosedApprovalNoLongerTakesReturn() async throws {
        for approves in [true, false] {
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
            if approves {
                XCTAssertTrue(shown.performKeyEquivalent(with: returnKey), "Return approves while it is open")
            } else {
                press(closing)
            }
            try await wait { !shown.isVisible && decisions == (approves ? 1 : 0) }

            XCTAssertFalse(shown.performKeyEquivalent(with: returnKey), "Return is no longer the popover's")
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(decisions, approves ? 1 : 0, "a Return after it closed decides nothing")
            XCTAssertEqual(errors, [])
        }
    }
}
