// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import Foundation
@testable import HubCore
import HubLink
import NoodleCore
import XCTest

/// The same noodlet as the Library and its conversation card see it, before and after its bot adds controls.
@MainActor final class HubPlayTests: XCTestCase {
    private final class Runner: HubNoodletRunning {
        var capabilities: [String]?
        var repeated = false, overtaken = false
        var saves: [AppletRequest] = []
        var nextChange: AppletDataChange?
        var starts: [AppletRequest] = []
        var closed: [UUID] = []
        var revision: String?
        let artifact = UUID()
        var indexDigest: String?
        var updateCalls = 0
        var offsets = [Int]()
        var item = AppletItem(path: "", title: "Chess", runtime: "html")
        func start(agents: [AgentRecord]) {}
        func hasPreview(_ url: URL) async -> Bool { false }
        var restarting = false, empty = false
        func listedNoodlets() async throws -> [AppletItem] {
            if restarting { throw LinkError("Restarting") }
            return empty ? [] : [item]
        }
        func companion(_ request: AppletRequest) async throws -> AppletResponse {
            var response = AppletResponse()
            response.title = item.title
            if request.operation == .open {
                starts.append(request)
                response.features = [AppletResponse.viewerFeature]
                response.sessionID = artifact
            }
            if request.operation == .close, let id = request.sessionID { closed.append(id) }
            if request.changesAfter == artifact, let nextChange {
                response.changeCursor = UUID()
                response.changes = [nextChange]
                self.nextChange = nil
            }
            if request.operation == .archive {
                if nextChange != nil { response.changeCursor = artifact }
                response.features = capabilities
                response.artifactID = artifact
                response.revision = "r1"
                response.manifest = item.manifest
                response.byteCount = 5000
                response.indexDigest = indexDigest
                response.indexPending = indexDigest == nil ? true : nil
                response.archiveBytes = 4000
            }
            if request.operation == .store {
                saves.append(request)
                response.repeatedWrite = repeated
                response.stored = overtaken ? .text("overtaken") : .bool(true)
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
        struct View: HubLiveView { func relay(to stream: any LinkServerStream) {} }
        var video = false
        func liveView(_ request: AppletRequest) async throws -> any HubLiveView {
            guard video else { throw LinkError("No live view") }
            return View()
        }
    }

    func testPersonalGrantAcrossDevicesRestartAndLossOfAccess() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        let owner = try hub.access.addUser(named: "Owner"), guest = try hub.access.addUser(named: "Guest")
        let bot = UUID(), id = UUID()
        let plan = try hub.access.addPlan(named: "Household")
        hub.access.setNoodletByteLimit(12345, in: plan)
        hub.access.move(owner, to: plan)
        hub.access.setOwner(owner, ofBot: bot)
        runner.item.noodletID = id
        runner.item.manifest = NoodletManifest(title: "Books")
        var now = Date()
        var shared = true
        func make() -> HubNoodlets {
            HubNoodlets(applets: runner, access: hub.access, directory: hub.root, shared: { user in
                shared && user.id == guest.id ? [id: HubSharedNoodlet(bot: bot, card: .own(.noodlet(id)))] : [:]
            }, now: { now })
        }
        var stores = make()
        func open(_ who: HubUser) async throws -> LinkNoodlet {
            try await stores.open(id, of: bot, for: who) { shared || who.id == owner.id }
        }
        func ask(_ page: LinkNoodlet, _ who: HubUser, _ operation: String = "personalWrite") async throws -> UUID? {
            let raw = try JSONSerialization.data(withJSONObject: [
                "operation": operation, "path": "book", "data": "eA==", "storeID": UUID().uuidString, "user": owner.id.uuidString
            ])
            _ = try await stores.call(.init(grant: page.grant, id: UUID(), offset: 0, total: raw.count, data: raw), for: who.id)
            return runner.saves.last?.storeContext?.storeID
        }
        let old = try await open(owner)
        XCTAssertNil(old.personalStore)
        XCTAssertNil(old.replaySafeWrites)
        do { _ = try await ask(old, owner); XCTFail("Fell back to shared") } catch {}
        runner.capabilities = [AppletResponse.personalFeature, AppletResponse.replayFeature]
        let one = try await open(owner), phone = try await open(guest), laptop = try await open(guest)
        XCTAssertEqual(phone.personalStore, true)
        XCTAssertEqual(phone.replaySafeWrites, true)
        func secret(_ page: LinkNoodlet, _ user: HubUser, _ action: String) async throws -> NoodletValue {
            let data = try JSONEncoder().encode(NoodletStoreCall(operation: "secret", action: action, name: "key", value: "value"))
            let bytes = try await stores.call(.init(grant: page.grant, id: UUID(), offset: 0, total: data.count, data: data), for: user.id)
            return try JSONDecoder().decode(NoodletValue.self, from: XCTUnwrap(bytes))
        }
        let names = try await secret(phone, guest, "names")
        let empty = try await secret(phone, guest, "get")
        XCTAssertEqual(names, .names([]))
        XCTAssertEqual(empty, .null)
        for action in ["set", "delete"] {
            do { _ = try await secret(phone, guest, action); XCTFail(action) } catch {}
        }
        XCTAssertTrue(runner.saves.isEmpty)
        for action in ["get", "set", "delete", "names"] {
            _ = try await secret(one, owner, action)
            XCTAssertEqual(runner.saves.last?.store?.action, action)
        }
        var recipients = [UUID]()
        var events = [LinkEvent]()
        stores.changed = { recipients.append($0); events.append($1) }
        _ = try await ask(one, owner, "write")
        XCTAssertEqual(Set(recipients), [owner.id, guest.id])
        XCTAssertEqual(events, Array(repeating: .noodletDataChanged(noodletID: id, path: "book", personal: false), count: 2))
        recipients.removeAll()
        events.removeAll()
        let origin = UUID()
        let edit = try JSONEncoder().encode(NoodletStoreCall(operation: "write", path: "a", data: "YQ==", pageID: origin))
        _ = try await stores.call(.init(grant: one.grant, id: UUID(), offset: 0, total: edit.count, data: edit, pageID: UUID()), for: owner.id)
        XCTAssertEqual(recipients.count, 2)
        for (person, event) in zip(recipients, events) {
            XCTAssertEqual(event, .noodletDataChanged(noodletID: id, path: "a", personal: false,
                                                      pageID: person == owner.id ? origin : nil))
        }
        recipients.removeAll()
        events.removeAll()
        runner.repeated = true
        _ = try await ask(one, owner, "write")
        runner.repeated = false
        runner.overtaken = true
        _ = try await ask(one, owner, "write")
        runner.overtaken = false
        shared = false
        _ = try await ask(one, owner, "write")
        XCTAssertEqual(recipients, [owner.id])
        shared = true
        recipients.removeAll()
        events.removeAll()
        let owned = try await ask(one, owner)
        XCTAssertEqual(recipients, [owner.id])
        XCTAssertEqual(events, [.noodletDataChanged(noodletID: id, path: "book", personal: true)])
        let first = try await ask(phone, guest)
        XCTAssertEqual(runner.saves.last?.storeContext?.limit, 12345)
        XCTAssertEqual(recipients, [owner.id, guest.id])
        XCTAssertNotNil(first)
        XCTAssertNotEqual(owned, first)
        for (viewer, slot) in [(owner, owned), (guest, first)] {
            do {
                _ = try await stores.liveView(id, of: bot, for: viewer, supportsViewer: true, mayOpen: { true })
                XCTFail("The stand-in has no video")
            } catch {}
            XCTAssertEqual(runner.starts.last?.viewer?.storeID, slot)
            XCTAssertEqual(runner.starts.last?.streamed, viewer.id == guest.id)
            XCTAssertEqual(runner.starts.last?.owner, bot.uuidString.lowercased())
            XCTAssertEqual(runner.closed.last, runner.artifact)
        }
        let personal = HubAccess(url: hub.root.appendingPathComponent("personal.json"), personal: true)
        let mac = HubNoodlets(applets: runner, access: personal, directory: hub.root, shared: { _ in [:] }, now: Date.init)
        _ = try? await mac.liveView(id, of: bot, for: guest, supportsViewer: true, mayOpen: { true })
        XCTAssertEqual(runner.starts.last?.owner, bot.uuidString.lowercased())
        XCTAssertEqual(runner.starts.last?.streamed, true)
        recipients.removeAll()
        events.removeAll()
        stores.receive([.init(noodlet: id, path: "guest", personal: true, storeID: first),
                        .init(noodlet: id, path: "missing", personal: true, storeID: UUID()),
                        .init(noodlet: id, path: "mac", personal: true, storeID: nil)])
        XCTAssertEqual(recipients, [guest.id])
        XCTAssertEqual(events, [.noodletDataChanged(noodletID: id, path: "guest", personal: true)])
        recipients.removeAll()
        stores.receive([.init(noodlet: id, path: "shared", personal: false, storeID: nil)])
        XCTAssertEqual(Set(recipients), [owner.id, guest.id])
        runner.video = true
        runner.closed.removeAll()
        var allowed = true
        _ = try await stores.liveView(id, of: bot, for: guest, supportsViewer: true, mayOpen: { allowed })
        _ = try await stores.liveView(id, of: bot, for: guest, supportsViewer: true, mayOpen: { allowed })
        XCTAssertEqual(runner.starts.last?.resumeViewers, [runner.artifact])
        allowed = false
        stores.accessChanged()
        for _ in 0..<20 where runner.closed.isEmpty { await Task.yield() }
        XCTAssertEqual(runner.closed, [runner.artifact])
        let second = try await ask(laptop, guest, "personalRead")
        XCTAssertEqual(first, second)
        do { _ = try await ask(phone, owner); XCTFail("Owner used guest grant") } catch {}
        for command in ["forgetPersonal", "secret", "writeOnce"] {
            do { _ = try await ask(phone, guest, command); XCTFail("Forwarded " + command) } catch {}
        }
        hub.access.setSuspended(true, for: guest)
        stores.accessChanged()
        now.addTimeInterval(31 * 86400)
        stores.accessChanged()
        hub.access.setSuspended(false, for: guest)
        hub.access.setOffers(.noodlets, false)
        stores.accessChanged()
        now.addTimeInterval(31 * 86400)
        stores.accessChanged()
        hub.access.setOffers(.noodlets, true)
        let resumed = try await ask(open(guest), guest)
        XCTAssertEqual(resumed, first)
        let reopened = try await open(guest)
        let raw = try JSONEncoder().encode(NoodletStoreCall(operation: "personalWrite", path: "key", data: "YQ=="))
        let transfer = UUID()
        _ = try await stores.call(.init(grant: reopened.grant, id: transfer, offset: 0, total: raw.count, data: raw.prefix(1)), for: guest.id)
        shared = false
        stores.accessChanged()
        shared = true
        do {
            _ = try await stores.call(.init(grant: reopened.grant, id: transfer, offset: 1, total: raw.count,
                                            data: raw.dropFirst()), for: guest.id)
            XCTFail("Resumed a revoked grant")
        } catch {}
        now.addTimeInterval(29 * 86400)
        stores = make()
        let recovered = try await ask(open(guest), guest)
        XCTAssertEqual(first, recovered)
        shared = false
        stores.accessChanged()
        now.addTimeInterval(30 * 86400)
        stores.accessChanged()
        shared = true
        let fresh = try await ask(open(guest), guest)
        XCTAssertNotEqual(first, fresh)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(runner.saves.contains { $0.store?.operation == "forgetPersonal" && $0.storeContext?.storeID == first })
    }

    func testHostedWriteWakesTheHubThroughTheArchiveCursor() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        let owner = try hub.access.addUser(named: "Ada")
        let id = UUID(), bot = UUID()
        hub.access.setOwner(owner, ofBot: bot)
        runner.item.noodletID = id
        runner.item.manifest = NoodletManifest(title: "Chess")
        runner.nextChange = .init(noodlet: id, path: "book", personal: false, storeID: nil)
        let stores = HubNoodlets(applets: runner, access: hub.access, directory: hub.root, shared: { _ in [:] }, now: Date.init)
        var notices = [LinkEvent]()
        stores.changed = { user, event in
            XCTAssertEqual(user, owner.id)
            notices.append(event)
        }
        _ = try await stores.open(id, of: bot, for: owner) { true }
        for _ in 0..<100 where notices.isEmpty { await Task.yield() }
        XCTAssertEqual(notices, [.noodletDataChanged(noodletID: id, path: "book", personal: false)])
    }

    func testLibraryKeepsLastResultThroughRestartButClearsAfterRemovalOrDisable() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Ada")
        let phone = try await hub.device("Phone", of: owner)
        let bot = try hub.repository.createAgent(named: "Kai").agent
        hub.access.setOwner(owner, ofBot: bot.id)
        let id = UUID()
        runner.item.noodletID = id
        runner.item.bot = bot.id.uuidString
        runner.item.manifest = NoodletManifest(title: "Chess")
        let library = HubLibrary(pairing: phone)
        try await library.refresh()
        XCTAssertEqual(library.noodlets.first?.id, id)
        runner.restarting = true
        try await library.refresh()
        XCTAssertEqual(library.unavailable, true)
        XCTAssertEqual(library.noodlets.first?.id, id)
        XCTAssertEqual(HubLibrary(pairing: phone).noodlets.first?.id, id)
        runner.restarting = false
        runner.empty = true
        try await library.refresh()
        XCTAssertEqual(library.unavailable, false)
        XCTAssertTrue(library.noodlets.isEmpty)
        XCTAssertEqual(library.disabled, false)
        runner.empty = false
        try await library.refresh()
        XCTAssertEqual(library.noodlets.first?.id, id)
        hub.access.setOffers(.noodlets, false)
        runner.restarting = true
        try await library.refresh()
        XCTAssertEqual(library.unavailable, false)
        XCTAssertTrue(library.noodlets.isEmpty)
        XCTAssertEqual(library.disabled, true)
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
