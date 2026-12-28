// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

/// Messenger tells each bot in a group where every member runs: on its own machine, or on another one by name.
final class ParticipantLocationTests: XCTestCase {
    private var repository: WorkspaceRepository!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-participant-location-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
    }

    func testEachMemberSaysWhereItRunsAndWhetherThatIsAnotherMachine() throws {
        let ada = try repository.createAgent(named: "Ada").agent, theo = try repository.createAgent(named: "Theo").agent
        let group = try repository.createGroup(named: "Dev", participantIDs: [ada.id, theo.id], existingAgents: repository.loadAgents())
        try repository.saveAgentLocations(AgentLocations(here: "Omarchy M1 Pro", elsewhere: [theo.id: "Petko's MacBook Pro"]))

        let roster = try repository.participantRoster(for: ada.id, conversationID: group.id)
        let me = try XCTUnwrap(roster.participants.first { $0.participant.agentID == ada.id })
        let other = try XCTUnwrap(roster.participants.first { $0.participant.agentID == theo.id })
        XCTAssertEqual(me.location, "Omarchy M1 Pro")
        XCTAssertEqual(me.remote, false)
        XCTAssertEqual(other.location, "Petko's MacBook Pro")
        XCTAssertEqual(other.remote, true)

        // Both fields reach the bot as their own keys, never folded into a name.
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(other)) as? [String: Any])
        XCTAssertEqual(listed["location"] as? String, "Petko's MacBook Pro")
        XCTAssertEqual(listed["remote"] as? Bool, true)
        XCTAssertEqual((listed["participant"] as? [String: Any])?["displayName"] as? String, "Theo")
    }

    func testWhereNoLocationsWereKeptNothingIsClaimed() throws {
        let ada = try repository.createAgent(named: "Ada").agent
        let group = try repository.createGroup(named: "Solo", participantIDs: [ada.id], existingAgents: repository.loadAgents())
        let me = try XCTUnwrap(repository.participantRoster(for: ada.id, conversationID: group.id).participants.first)
        XCTAssertNil(me.location)
        XCTAssertNil(me.remote)
        XCTAssertNil(repository.loadAgentLocations())
    }
}
