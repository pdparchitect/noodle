// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import Testing

/// A tool that comes with a whole manual no longer pushes the call and the decision off the phone's approval sheet:
/// the manual folds, and the sheet opens at full height only when the call itself has more to read than half shows.
@MainActor struct ApprovalSheetTests {
    @Test func permissionNotificationOpensTheChatWithoutOfferingAQuickApproval() {
        let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Ada", provider: ""), createdAt: Date())
        let question = LinkNoodletPermission(id: UUID(), title: "Clouds", text: "Clouds wants the camera.", macOnly: false)
        let content = HeldCallNotification.permission(question, bot: bot, topic: "home")
        #expect(content.body.contains("Clouds"))
        #expect(content.categoryIdentifier != HeldCallNotification.category)
        #expect(PushTopic.route(userInfo: content.userInfo)?.conversation == bot.conversationID)
        #expect(content.userInfo[HeldCallNotification.approvalKey] as? String == question.id.uuidString)

        let member = LinkHostedMember(id: UUID(), draft: LinkBotDraft(name: "Bo", provider: ""), available: true, deviceName: "Mac",
                                      permissionQuestions: [question])
        let hosted = HeldCallNotification.permission(question, member: member, topic: "home")
        #expect(hosted.title == "Bo")
        #expect(hosted.categoryIdentifier != HeldCallNotification.category, "Never answered from the lock screen")
        #expect(hosted.userInfo[HeldCallNotification.approvalKey] as? String == question.id.uuidString)
    }

    @Test func onlyANotificationThatShowsTheWholeCallHasApprove() throws {
        func category(_ input: [String: String]) throws -> String {
            HeldCallNotification.content(try approval(input: input, reason: "Notes it."), botID: UUID(), botName: "Bo", topic: "home").categoryIdentifier
        }
        #expect(try category(["id": "NOO-412"]) == HeldCallNotification.category)
        #expect(try category(["body": String(repeating: "word ", count: 60)]) == HeldCallNotification.longCategory)
    }

    private func approval(description: String = "", input: [String: String], reason: String) throws -> LinkApproval {
        let data = try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
        return LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Linear", tool: "save_comment", toolDescription: description,
                            input: String(decoding: data, as: UTF8.self), reason: reason, createdAt: Date())
    }

    @Test func aShortCallOpensAtHalfHeightWhateverItsToolsManual() throws {
        let manual = String(repeating: "Create or update a comment on a Linear issue, project, initiative or document. ", count: 30)
        #expect(!ApprovalSheetLayout.opensAtFullHeight(try approval(description: manual, input: ["ip": "198.51.100.23"],
                                                                     reason: "Blocks the scanner.")))
    }

    @Test func aCallWithMuchToReadOpensAtFullHeight() throws {
        let body = "Shipped in 0.111.0: the approval sheet keeps the decision in view, and the tool's description folds to three lines."
        #expect(ApprovalSheetLayout.opensAtFullHeight(try approval(input: ["issueId": "NOO-412", "body": body],
                                                                    reason: "Petko asked me to note the release on the issue.")))
        let script = Array(repeating: "swift test --filter ApprovalSheetTests", count: 6).joined(separator: "\n")
        #expect(ApprovalSheetLayout.opensAtFullHeight(try approval(input: ["command": script], reason: "Runs the checks.")))
    }

    @Test func linesAreCountedFromBreaksAndLength() {
        #expect(ApprovalSheetLayout.estimatedLines("") == 1)
        #expect(ApprovalSheetLayout.estimatedLines("One short line.") == 1)
        #expect(ApprovalSheetLayout.estimatedLines("one\ntwo\nthree") == 3)
        #expect(ApprovalSheetLayout.estimatedLines(String(repeating: "a", count: ApprovalSheetLayout.lineLength * 2 + 1)) == 3)
    }
}
