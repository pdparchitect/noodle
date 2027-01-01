// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Testing
@testable import NoodleWindowsApp

struct ToolRequestCardTests {
    private func card(_ state: LinkToolRequest.State, owner: Bool) -> ShownToolRequest {
        let request = LinkToolRequest(id: UUID(), botID: UUID(), conversationID: UUID(), catalogueID: "gmail",
                                      name: "Gmail", summary: "Read email", iconName: "gmail", reason: "Find a receipt",
                                      createdAt: Date(), expiresAt: Date().addingTimeInterval(86400), state: state)
        return ShownToolRequest(request: request, canAnswer: owner, ownerName: "Alex")
    }

    @Test func ownerSeesActionsOnlyWhileWaiting() {
        let waiting = card(.waiting, owner: true)
        #expect(waiting.title == "Wants to Use Gmail")
        #expect(waiting.pending)
        #expect(waiting.status() == nil)
        let connected = card(.connected, owner: true)
        #expect(connected.title == "Gmail")
        #expect(!connected.pending)
        #expect(connected.status(connectionName: "Work") == "Connected with Work")
        for state in [LinkToolRequest.State.declined, .expired, .withdrawn] {
            #expect(card(state, owner: true).status() == "Not connected")
        }
    }

    @MainActor @Test func anotherAccountGetsADistinctName() throws {
        let endpoint = try #require(URL(string: "https://example.org"))
        let preset = LinkToolPreset(id: "gmail", name: "Gmail", summary: "", instructions: "", endpoint: endpoint)
        let draft = ToolRequestCard.newAccount(preset, existing: ["gmail", "Gmail 2"])
        #expect(draft.name == "Gmail 3")
        #expect(draft.endpoint == endpoint)
    }

    @Test func guestNeverSeesConnectionNames() {
        #expect(!card(.waiting, owner: false).pending)
        #expect(card(.waiting, owner: false).status() == "Waiting for Alex")
        #expect(card(.connected, owner: false).status(connectionName: "Personal") == "Connected")
        #expect(card(.declined, owner: false).status(connectionName: "Work") == "Not connected")
    }
}
