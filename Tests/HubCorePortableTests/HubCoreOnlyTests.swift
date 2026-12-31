// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import NoodleCore
import XCTest

/// The Hub's core alone, as a Hub without Noodle Computer, Browser or Applet, calls or file pictures runs:
/// devices pair, keep bots and talk with them, and are refused what this Hub does not keep.
@MainActor final class HubCoreOnlyTests: XCTestCase {
    func testAHubWithoutTheMacsAreasKeepsBotsAndRefusesTheRest() async throws {
        let hub = try TestHub(self)
        try await hub.start()
        let access = hub.access
        let plan = try access.addPlan(named: "Family")
        access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan)
        let ada = try access.addUser(named: "Ada")
        access.move(ada, to: plan)
        let device = try await hub.device("Mac", of: ada)

        guard case .bot(let bot) = try await device.request(.createBot(LinkBotDraft(name: "Alfred", provider: "claude-code"))) else {
            return XCTFail("no bot")
        }
        _ = try await device.request(.send(LinkOutgoingMessage(conversationID: bot.conversationID, id: UUID(), body: "Hi")))
        guard case .messages(let page) = try await device.request(.messages(conversationID: bot.conversationID, after: 0)) else {
            return XCTFail("no messages")
        }
        XCTAssertEqual(page.messages.last?.body, "Hi")

        let refused: [(LinkRequest, String)] = [
            (.computers, "This Noodle Hub does not keep computers."),
            (.browsers, "This Noodle Hub does not keep browsers."),
            (.noodletArchive(grant: UUID(), offset: 0), "This Noodle Hub does not run noodlets."),
        ]
        for (request, refusal) in refused {
            do {
                _ = try await device.request(request)
                XCTFail("\(request) was answered")
            } catch {
                XCTAssertEqual(error.localizedDescription, refusal, "\(request)")
            }
        }
    }
}
