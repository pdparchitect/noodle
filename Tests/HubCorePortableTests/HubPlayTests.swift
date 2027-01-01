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
        var revision: String?
        let artifact = UUID()
        var indexDigest: String?
        var updateCalls = 0
        var offsets = [Int]()
        var item = AppletItem(path: "", title: "Chess", runtime: "html")
        func start(agents: [AgentRecord]) {}
        func hasPreview(_ url: URL) async -> Bool { false }
        func listedNoodlets() async throws -> [AppletItem] { [item] }
        func companion(_ request: AppletRequest) async throws -> AppletResponse {
            var response = AppletResponse()
            response.title = item.title
            if request.operation == .archive {
                response.artifactID = artifact
                response.revision = "r1"
                response.manifest = item.manifest
                response.byteCount = 5000
                response.indexDigest = indexDigest
                response.indexPending = indexDigest == nil ? true : nil
                response.archiveBytes = 4000
            }
            if request.operation == .noodletUpdate {
                guard request.artifactID == artifact, request.owner == item.bot?.lowercased() else {
                    throw LinkError("Wrong artifact or owner")
                }
                updateCalls += 1
                if let parts = request.partRequests {
                    response.partSlices = parts.map { .init(id: $0.id, offset: $0.offset, data: Data([2])) }
                } else {
                    response.data = Data([1])
                    response.byteCount = 1
                }
            }
            if request.includePreview == true, let revision {
                response.previewRevision = revision
                if let offset = request.offset {
                    offsets.append(offset)
                    response.data = Data("video".utf8).dropFirst(offset).prefix(3)
                    response.mediaType = "video/mp4"
                    response.byteCount = 5
                } else {
                    response.mediaType = "image/png"
                    response.data = Data([1])
                }
            }
            response.sourcePath = item.path
            response.category = item.manifest?.category
            response.controls = item.manifest?.controls
            return response
        }
        func liveView(_ request: AppletRequest) async throws -> any HubLiveView { throw LinkError("No live view") }
    }

    func testIndexAndPartSlicesRequireTheCurrentUsersLiveGrant() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Ada")
        let other = try hub.access.addUser(named: "Lee")
        let phone = try await hub.device("Phone", of: owner)
        let outsider = try await hub.device("Mac", of: other)
        let agent = try hub.repository.createAgent(named: "Kai").agent
        hub.access.setOwner(owner, ofBot: agent.id)
        let id = UUID()
        runner.item.noodletID = id
        runner.item.bot = agent.id.uuidString
        runner.item.manifest = NoodletManifest(title: "Chess")
        guard case .noodlet(let old) = try await phone.request(.ownNoodlet(id: id)) else { return XCTFail("Missing archive") }
        XCTAssertNil(old.indexDigest)
        XCTAssertEqual(old.indexPending, true)
        runner.indexDigest = String(repeating: "a", count: 64)
        guard case .noodlet(let opened) = try await phone.request(.ownNoodlet(id: id)) else { return XCTFail("Missing archive") }
        XCTAssertEqual(opened.indexDigest, runner.indexDigest)
        XCTAssertNil(opened.indexPending)
        XCTAssertEqual(opened.archiveBytes, 4000)
        let part = LinkNoodletPart(id: String(repeating: "b", count: 64), offset: 524288)
        let page = LinkRequest.noodletIndex(.init(grant: opened.grant, offset: 0))
        let batch = LinkRequest.noodletParts(.init(grant: opened.grant, parts: [part]))
        let index = try await phone.request(page)
        let slices = try await phone.request(batch)
        XCTAssertEqual(index, .chunk(data: Data([1]), total: 1))
        XCTAssertEqual(slices, .noodletSlices([.init(id: part.id, offset: part.offset, data: Data([2]))]))
        for bad in [LinkRequest.noodletIndex(.init(grant: old.grant, offset: 0)),
                    .noodletIndex(.init(grant: opened.grant, offset: -1)),
                    .noodletParts(.init(grant: opened.grant, parts: Array(repeating: part, count: 129)))] {
            do { _ = try await phone.request(bad); XCTFail("Accepted an invalid request") } catch {}
        }
        for ask in [page, batch] {
            do { _ = try await outsider.request(ask); XCTFail("Shared another user’s grant") } catch {}
        }
        hub.access.setOwner(other, ofBot: agent.id)
        for ask in [page, batch] {
            do { _ = try await phone.request(ask); XCTFail("Access had been revoked") } catch {}
        }
        XCTAssertEqual(runner.updateCalls, 2)
    }

    func testCardClipIsBoundToThePostedAttachmentAndCurrentRevision() async throws {
        let runner = Runner()
        let hub = try TestHub(self, applets: runner)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Ada")
        let other = try hub.access.addUser(named: "Lee")
        let phone = try await hub.device("Phone", of: owner)
        let outsider = try await hub.device("Mac", of: other)
        let agent = try hub.repository.createAgent(named: "Kai").agent
        hub.access.setOwner(owner, ofBot: agent.id)
        let group = try hub.bots.createGroup(LinkGroupDraft(name: "Games", botIDs: [agent.id]), for: owner)
        let id = UUID()
        runner.item.noodletID = id
        runner.item.path = hub.repository.directory(for: agent).appendingPathComponent("Chess.noodlet").path
        let attachment = try hub.repository.importLinkAttachment(NoodletLink.url(for: id), into: group.id)
        let unposted = try hub.repository.importLinkAttachment(NoodletLink.url(for: id), into: group.id)
        _ = try hub.repository.sendAgentMessage(agentID: agent.id, conversationID: group.id, body: "Chess", attachmentIDs: [attachment.id])
        runner.revision = "r1"
        guard case .linkCard(let card?) = try await phone.request(.linkCard(conversationID: group.id, attachmentID: attachment.id)) else {
            return XCTFail("Missing group card")
        }
        let revision = try XCTUnwrap(card.previewRevision)
        let library = HubLibrary(pairing: phone)
        let copy = try await library.cardClip(conversationID: group.id, attachmentID: attachment.id, revision: revision)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy)), Data("video".utf8))
        XCTAssertEqual(runner.offsets, [0, 3])
        for (device, link) in [(outsider, attachment.id), (phone, unposted.id)] {
            do {
                _ = try await device.request(.linkCardClip(conversationID: group.id, attachmentID: link, previewRevision: revision, offset: 3))
                XCTFail("A chunk requires access to this exact post")
            } catch {}
        }
        XCTAssertEqual(runner.offsets, [0, 3])
        for next in ["r2", nil] {
            runner.revision = next
            let stale = try? await library.cardClip(conversationID: group.id, attachmentID: attachment.id, revision: revision)
            XCTAssertNil(stale)
        }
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
