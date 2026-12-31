// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import Foundation
import HubCore
import HubLink
import NoodleCore
import XCTest

/// The same noodlet as the Library and its conversation card see it, before and after its bot adds controls.
@MainActor final class HubPlayTests: XCTestCase {
    private final class Runner: HubNoodletRunning {
        var item = AppletItem(path: "", title: "Chess", runtime: "html")
        func start(agents: [AgentRecord]) {}
        func hasPreview(_ url: URL) async -> Bool { false }
        func listedNoodlets() async throws -> [AppletItem] { [item] }
        func companion(_ request: AppletRequest) async throws -> AppletResponse {
            var response = AppletResponse()
            response.title = item.title
            response.sourcePath = item.path
            response.category = item.manifest?.category
            response.controls = item.manifest?.controls
            return response
        }
        func liveView(_ request: AppletRequest) async throws -> any HubLiveView { throw LinkError("No live view") }
    }

    func testControllerSupportReachesTheDeviceWithoutChangingIsGame() async throws {
        let runner = Runner()
        let hub = try TestHub(self, applets: runner)
        try await hub.start()
        let user = try hub.access.addUser(named: "Ada")
        let device = try await hub.device("Phone", of: user)
        let library = HubLibrary(pairing: device)
        let agent = try hub.repository.createAgent(named: "Kai").agent
        hub.access.setOwner(user, ofBot: agent.id)
        let id = UUID()
        runner.item.noodletID = id
        runner.item.bot = agent.id.uuidString
        runner.item.manifest = NoodletManifest(title: runner.item.title)
        runner.item.manifest?.category = "games"
        runner.item.path = hub.repository.directory(for: agent).appendingPathComponent("Chess.noodlet").path
        let chat = try XCTUnwrap(hub.repository.loadConversations().first).id
        let attachment = try hub.repository.importLinkAttachment(NoodletLink.url(for: id), into: chat)
        _ = try hub.repository.sendAgentMessage(agentID: agent.id, conversationID: chat, body: "Chess", attachmentIDs: [attachment.id])

        for supported in [false, true] {
            runner.item.manifest?.controls = supported ? Gamepad(buttons: [.init(key: "space")]) : nil
            try await library.refresh()
            let listing = try XCTUnwrap(library.listings(computers: [], browsers: []) { $0 }.first)
            XCTAssertTrue(listing.isGame)
            XCTAssertEqual(listing.hasControls, supported)
            XCTAssertEqual(listing.playCategory, supported ? "games" : nil)
            guard case .linkCard(let card?) = try await device.request(.linkCard(conversationID: chat, attachmentID: attachment.id)) else {
                return XCTFail("Expected a noodlet card")
            }
            XCTAssertEqual(card.isGame, true)
            XCTAssertEqual(card.hasControls, supported)
        }
    }
}
