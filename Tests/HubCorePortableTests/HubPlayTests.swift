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
        XCTAssertNil(one.shareOwnerID)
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
        // By the clock, as a busy Mac can go through any number of yields before the other side runs.
        let deadline = ContinuousClock.now + .seconds(20)
        while runner.closed.isEmpty, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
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
        // By the clock, as a busy Mac can go through any number of yields before the other side runs.
        let deadline2 = ContinuousClock.now + .seconds(20)
        while notices.isEmpty, ContinuousClock.now < deadline2 { try? await Task.sleep(for: .milliseconds(2)) }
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

#if os(macOS) || os(Linux)
extension HubPlayTests {
    private func payload(_ source: UUID, people: [UUID]? = nil, version: String = "first",
                         extra: [String: Data] = [:], hidden: Bool = false) throws -> Data {
        var manifest = NoodletManifest(title: version)
        manifest.isPrivate = hidden
        var files = extra
        files["noodlet.json"] = try JSONEncoder().encode(manifest)
        files["index.html"] = Data(version.utf8)
        return try JSONEncoder().encode(LinkNoodletShare(sourceID: source, people: people, files: files,
                                                        sharedData: ["book": Data(version.utf8)]))
    }

    func testNoodletSharingOnTheWire() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner, separatePins: true)
        try await hub.start()
        let ada = try hub.access.addUser(named: "Ada")
        let lee = try hub.access.addUser(named: "Lee")
        let sam = try hub.access.addUser(named: "Sam")
        hub.access.setAdmin(true, for: sam)
        let owner = try await hub.device("Owner", of: ada)
        let guest = try await hub.device("Guest", of: lee)
        let admin = try await hub.device("Admin", of: sam)
        func rejects(_ device: HubPairing, _ request: LinkRequest, line: UInt = #line) async {
            do { _ = try await device.request(request); XCTFail("Expected refusal", line: line) } catch {}
        }
        func upload(_ payload: Data) -> LinkRequest {
            .shareNoodlet(.init(id: UUID(), offset: 0, total: payload.count, data: payload))
        }
        let source = UUID()
        let initial = try payload(source, people: [lee.id])
        guard case .status(let beforeOptIn) = try await owner.request(.status) else { return XCTFail() }
        XCTAssertEqual(beforeOptIn.acceptsNoodlets, false)
        await rejects(owner, upload(initial))
        hub.access.setAcceptsNoodlets(true)
        guard case .status(let afterOptIn) = try await owner.request(.status) else { return XCTFail() }
        XCTAssertEqual(afterOptIn.acceptsNoodlets, true)
        let id = UUID()
        _ = try await owner.request(.shareNoodlet(.init(id: id, offset: 0, total: initial.count, data: initial.prefix(8))))
        guard case .noodlets(let pending, _, _) = try await guest.request(.noodlets) else { return XCTFail() }
        XCTAssertTrue(pending.isEmpty)
        _ = try await owner.request(.shareNoodlet(.init(id: id, offset: 8, total: initial.count, data: initial.dropFirst(8))))
        guard case .noodlets(let listed, _, _) = try await guest.request(.noodlets),
              let item = listed.first else { return XCTFail("Missing copy") }
        XCTAssertNotEqual(item.id, source)
        XCTAssertEqual(item.share?.sourceID, source)
        XCTAssertEqual(item.share?.ownerID, ada.id)
        XCTAssertEqual(item.share?.ownerName, "Ada")
        XCTAssertNil(item.share?.people)
        let open = LinkRequest.ownNoodlet(id: item.id)
        await rejects(admin, open)
        await rejects(guest, .adminNoodlets)
        await rejects(guest, .withdrawNoodlet(id: item.id))
        await rejects(guest, .setNoodletPeople(id: item.id, people: nil))
        guard case .noodlet(let old) = try await guest.request(open),
              case .noodlet(let mine) = try await owner.request(open) else { return XCTFail() }
        XCTAssertEqual(old.shareOwnerID, ada.id)
        XCTAssertEqual(mine.shareOwnerID, ada.id)
        func ask(_ device: HubPairing, _ page: LinkNoodlet, _ op: String, _ value: String? = nil) async throws -> NoodletValue {
            let call = NoodletStoreCall(operation: op, path: "book", data: value.map { Data($0.utf8).base64EncodedString() },
                                         action: value == nil ? "get" : "set", name: "key", value: value)
            let bytes = try JSONEncoder().encode(call)
            let piece = LinkNoodletCall(grant: page.grant, id: UUID(), offset: 0, total: bytes.count, data: bytes)
            guard case .noodletAnswer(let raw) = try await device.request(.noodletCall(piece)) else { throw LinkError("No answer") }
            return try JSONDecoder().decode(NoodletValue.self, from: raw)
        }
        let seed = try await ask(guest, old, "read")
        XCTAssertEqual(seed, .text(Data("first".utf8).base64EncodedString()))
        _ = try await ask(guest, old, "write", "edit")
        _ = try await ask(guest, old, "personalWrite", "mine")
        _ = try await ask(owner, mine, "secret", "entered here")
        let otherSave = try await ask(owner, mine, "personalRead")
        let secret = try await ask(guest, old, "secret")
        XCTAssertEqual(otherSave, .null)
        XCTAssertEqual(secret, .null)
        let archive = LinkRequest.noodletArchive(grant: old.grant, offset: 0)
        let before = try await guest.request(archive)
        guard case .chunk(let bytes, _) = before else { return XCTFail() }
        let packed = hub.root.appendingPathComponent("Archive")
        let unpacked = hub.root.appendingPathComponent("Files")
        try bytes.write(to: packed)
        try NoodletArchive.extract(packed, to: unpacked)
        let index = try NoodletIndex(files: ["index.html", "noodlet.json"].map { try NoodletIndex.file($0, in: unpacked) })
        XCTAssertEqual(index.revision, old.revision)
        let page = LinkRequest.noodletIndex(.init(grant: old.grant, offset: 0))
        let html = LinkNoodletPart(id: NoodletIndex.sha256(Data("first".utf8)))
        let parts = LinkRequest.noodletParts(.init(grant: old.grant, parts: [html]))
        for request in [page, parts] { await rejects(owner, request) }
        guard case .chunk(let encoded, let total) = try await guest.request(page) else { return XCTFail() }
        XCTAssertEqual(total, encoded.count)
        XCTAssertEqual(try NoodletIndex.verified(encoded, digest: XCTUnwrap(old.indexDigest),
                                                 revision: old.revision, byteCount: old.byteCount), index)
        let slices = try await guest.request(parts)
        XCTAssertEqual(slices, .noodletSlices([.init(id: html.id, offset: 0, data: Data("first".utf8))]))
        await rejects(owner, upload(try payload(source, hidden: true)))
        _ = try await owner.request(upload(payload(source, people: [], version: "second")))
        let after = try await guest.request(archive)
        XCTAssertEqual(after, before)
        for request in [page, parts] { await rejects(guest, request) }
        guard case .noodlet(let updated) = try await guest.request(open),
              case .noodlets(let all, _, _) = try await owner.request(.noodlets) else { return XCTFail() }
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.share?.people, [lee.id])
        XCTAssertNotEqual(updated.revision, old.revision)
        XCTAssertEqual(updated.noodletID, item.id)
        XCTAssertEqual(updated.shareOwnerID, ada.id)
        let shared = try await ask(guest, updated, "read")
        let personal = try await ask(guest, updated, "personalRead")
        XCTAssertEqual(shared, .text(Data("edit".utf8).base64EncodedString()))
        XCTAssertEqual(personal, .text(Data("mine".utf8).base64EncodedString()))
        let newPage = LinkRequest.noodletIndex(.init(grant: updated.grant, offset: 0))
        let newParts = LinkRequest.noodletParts(.init(grant: updated.grant, parts: [.init(id: NoodletIndex.sha256(Data("second".utf8)))]))
        _ = try await guest.request(newPage)
        _ = try await guest.request(newParts)
        await rejects(guest, .noodletParts(.init(grant: updated.grant, parts: [html])))
        _ = try await owner.request(.setNoodletPeople(id: item.id, people: [sam.id]))
        for request in [newPage, newParts] { await rejects(guest, request) }
        await rejects(guest, archive)
        await rejects(guest, open)
        _ = try await owner.request(.setNoodletPeople(id: item.id, people: nil))
        await rejects(guest, archive)
        _ = try await owner.request(upload(payload(UUID())))
        let library = HubLibrary(pairing: guest), ownersLibrary = HubLibrary(pairing: owner)
        try await library.refresh()
        let kept = try XCTUnwrap(library.noodlets.first { $0.id != item.id }?.id)
        var notified: UUID?
        let existing = hub.bots.onChange
        hub.bots.onChange = { user, event in
            if user == lee.id, case .pinChanged(let id, _) = event { notified = id }
            existing?(user, event)
        }
        _ = try await guest.request(.pin(.init(conversationID: kept, pinned: true)))
        XCTAssertEqual(notified, kept)
        try await library.refresh()
        let date = try XCTUnwrap(library.noodlets.first { $0.id == kept }?.pinnedAt)
        try await ownersLibrary.refresh()
        XCTAssertNil(ownersLibrary.noodlets.first { $0.id == kept }?.pinnedAt)
        hub.access.setOffers(.noodlets, false)
        try await library.refresh()
        XCTAssertEqual(library.disabled, true)
        runner.restarting = true
        hub.access.setOffers(.noodlets, true)
        // A withdrawal between pieces must win even when the uploader still has the old item.
        let update = try payload(source, people: [], version: "third")
        let transfer = UUID()
        _ = try await owner.request(.shareNoodlet(.init(id: transfer, offset: 0, total: update.count, data: update.prefix(8))))
        guard case .noodlet(let current) = try await guest.request(open) else { return XCTFail() }
        _ = try await admin.request(.withdrawNoodlet(id: item.id))
        await rejects(guest, .noodletIndex(.init(grant: current.grant, offset: 0)))
        await rejects(guest, .noodletParts(.init(grant: current.grant, parts: [.init(id: NoodletIndex.sha256(Data("second".utf8)))])))
        XCTAssertEqual(runner.updateCalls, 0)
        do {
            _ = try await owner.request(.shareNoodlet(.init(id: transfer, offset: 8, total: update.count, data: update.dropFirst(8))))
            XCTFail("Update recreated a withdrawn copy")
        } catch {
            XCTAssertEqual(error as? LinkError,
                           LinkError("This shared copy no longer exists. Share the noodlet again to create a new copy."))
        }
        try await library.refresh()
        XCTAssertEqual(library.disabled, false)
        XCTAssertEqual(library.unavailable, true)
        XCTAssertEqual(library.noodlets.map(\.id), [kept])
        XCTAssertEqual(library.noodlets.first?.pinnedAt, date)
        try await ownersLibrary.refresh()
        XCTAssertEqual(ownersLibrary.noodlets.map(\.id), [kept])
        XCTAssertNil(ownersLibrary.noodlets.first?.pinnedAt)
        runner.restarting = false
        try await library.refresh()
        try await ownersLibrary.refresh()
        XCTAssertEqual(library.noodlets.first?.pinnedAt, date)
        XCTAssertNil(ownersLibrary.noodlets.first?.pinnedAt)
        await rejects(guest, open)
        hub.access.remove(ada)
        guard case .noodlets(let remaining, _, _) = try await admin.request(.adminNoodlets) else { return XCTFail() }
        XCTAssertEqual(remaining.first?.share?.ownerID, ada.id)
        _ = try await guest.request(.ownNoodlet(id: kept))
        _ = try await admin.request(.withdrawNoodlet(id: kept))
        await rejects(guest, .ownNoodlet(id: kept))
    }

    /// The author's own picture comes along with the copy, and only those who may use the copy get it.
    func testASharedCopyShowsTheAuthorsPicture() async throws {
        let hub = try TestHub(self, applets: Runner())
        try await hub.start()
        let ada = try hub.access.addUser(named: "Ada"), lee = try hub.access.addUser(named: "Lee"), sam = try hub.access.addUser(named: "Sam")
        hub.access.setAcceptsNoodlets(true)
        let owner = try await hub.device("Owner", of: ada), guest = try await hub.device("Guest", of: lee)
        let stranger = try await hub.device("Stranger", of: sam)
        let source = UUID(), png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 7, count: 64))
        func share(_ extra: [String: Data], version: String) async throws -> LinkKeptNoodlet {
            let data = try payload(source, people: [lee.id], version: version, extra: extra)
            _ = try await owner.request(.shareNoodlet(.init(id: UUID(), offset: 0, total: data.count, data: data)))
            guard case .noodlets(let listed, _, _) = try await guest.request(.noodlets) else { throw LinkError("No list") }
            return try XCTUnwrap(listed.first)
        }
        let plain = try await share([:], version: "first")
        XCTAssertNil(plain.pictureRevision)
        let pictured = try await share(["preview.png": png], version: "second")
        XCTAssertEqual(pictured.id, plain.id)
        XCTAssertNotNil(pictured.pictureRevision)
        guard case .picture(let shown) = try await guest.request(.picture(.noodlet(pictured.id))) else { return XCTFail("No picture") }
        XCTAssertEqual(shown, png)
        do {
            _ = try await stranger.request(.picture(.noodlet(pictured.id)))
            XCTFail("Somebody it isn't shared with got its picture")
        } catch {}
        let other = try await share(["preview.png": Data("no picture".utf8)], version: "third")
        XCTAssertNil(other.pictureRevision)
    }

    func testDisabledSharingOnlyAllowsRemovingPeople() async throws {
        let hub = try TestHub(self, applets: Runner())
        try await hub.start()
        hub.access.setAcceptsNoodlets(true)
        let ada = try hub.access.addUser(named: "Ada")
        let lee = try hub.access.addUser(named: "Lee")
        let sam = try hub.access.addUser(named: "Sam")
        let owner = try await hub.device("Owner", of: ada)
        let guest = try await hub.device("Guest", of: lee)
        let other = try await hub.device("Other", of: sam)
        func rejects(_ device: HubPairing, _ request: LinkRequest, line: UInt = #line) async {
            do { _ = try await device.request(request); XCTFail("Expected refusal", line: line) } catch {}
        }
        let data = try payload(UUID())
        func upload() -> LinkRequest {
            .shareNoodlet(.init(id: UUID(), offset: 0, total: data.count, data: data))
        }
        _ = try await owner.request(upload())
        guard case .noodlets(let list, _, _) = try await owner.request(.noodlets),
              let id = list.first?.id else { return XCTFail("Missing copy") }
        let open = LinkRequest.ownNoodlet(id: id)
        func set(_ people: [UUID]?) -> LinkRequest { .setNoodletPeople(id: id, people: people) }
        hub.access.setAcceptsNoodlets(false)
        guard case .noodlet(let page) = try await other.request(open) else { return XCTFail() }
        await rejects(owner, upload())
        await rejects(guest, set([]))
        await rejects(owner, set([UUID()]))
        await rejects(owner, set([lee.id, lee.id]))
        _ = try await owner.request(set([lee.id, sam.id]))
        await rejects(owner, set(nil))
        _ = try await owner.request(set([lee.id]))
        await rejects(other, open)
        await rejects(other, .noodletArchive(grant: page.grant, offset: 0))
        await rejects(owner, set([sam.id]))
        await rejects(owner, set([lee.id, sam.id]))
        guard case .noodlet = try await guest.request(open) else { return XCTFail() }
        _ = try await owner.request(set([]))
        await rejects(guest, open)
        await rejects(owner, set([lee.id]))
        hub.access.setAcceptsNoodlets(true)
        await rejects(guest, open)
        await rejects(other, open)
        guard case .noodlets(let kept, _, _) = try await owner.request(.noodlets),
              case .noodlet(let mine) = try await owner.request(open) else { return XCTFail() }
        XCTAssertEqual(kept.first?.share?.people, [])
        let bytes = try JSONEncoder().encode(NoodletStoreCall(operation: "read", path: "book"))
        let read = LinkNoodletCall(grant: mine.grant, id: UUID(), offset: 0, total: bytes.count, data: bytes)
        guard case .noodletAnswer(let raw) = try await owner.request(.noodletCall(read)) else { return XCTFail() }
        XCTAssertEqual(try JSONDecoder().decode(NoodletValue.self, from: raw), .text(Data("first".utf8).base64EncodedString()))
        hub.access.setAcceptsNoodlets(false)
        _ = try await owner.request(.withdrawNoodlet(id: id))
        await rejects(owner, open)
    }

    func testNoodletSharingNeverRunsACopyOnTheHub() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        runner.video = true
        hub.access.setAcceptsNoodlets(true)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Ada")
        let guest = try hub.access.addUser(named: "Lee")
        let phone = try await hub.device("Phone", of: owner)
        let laptop = try await hub.device("Laptop", of: guest)
        let source = UUID()
        let bytes = try payload(source)
        _ = try await phone.request(.shareNoodlet(.init(id: UUID(), offset: 0, total: bytes.count, data: bytes)))
        guard case .noodlets(let list, _, _) = try await laptop.request(.noodlets),
              let copy = list.first?.id else { return XCTFail("Missing share") }
        XCTAssertNotEqual(copy, source)
        XCTAssertTrue(hub.access.streamsNoodlets(for: owner))
        XCTAssertTrue(hub.access.streamsNoodlets(for: guest))

        func refused(_ device: HubPairing, _ request: LinkRequest, line: UInt = #line) async {
            do {
                _ = try await device.request(request)
                XCTFail("Opened a live stream for an imported copy", line: line)
            } catch {
                XCTAssertEqual(error as? LinkError,
                               LinkError("Shared copies run on your device. This Hub can’t run or stream them."), line: line)
            }
        }
        // Old clients send the ordinary live request even when the item came from a share.
        await refused(phone, .openOwn(.noodlet(copy)))
        await refused(laptop, .openOwn(.noodlet(copy)))

        // Even a posted card that the companion says belongs to this bot cannot run a shared ID.
        let bot = try hub.repository.createAgent(named: "Kai").agent
        hub.access.setOwner(owner, ofBot: bot.id)
        let chat = try XCTUnwrap(hub.repository.loadConversations().first).id
        runner.item.noodletID = copy
        runner.item.bot = bot.id.uuidString
        runner.item.path = hub.repository.directory(for: bot).appendingPathComponent("Books.noodlet").path
        let card = try hub.repository.importLinkAttachment(NoodletLink.url(for: copy), into: chat)
        _ = try hub.repository.sendAgentMessage(agentID: bot.id, conversationID: chat, body: "Books", attachmentIDs: [card.id])
        await refused(phone, .openSurface(conversationID: chat, attachmentID: card.id))
        // Recheck at the point of launch, even if the caller already allowed a live session.
        let restored = HubNoodlets(applets: runner, access: hub.access, directory: hub.root.appendingPathComponent("Link"),
                                   shared: { _ in [:] }, now: Date.init)
        do {
            _ = try await restored.liveView(copy, of: bot.id, for: owner, supportsViewer: true, mayOpen: { true })
            XCTFail("The final launch gate accepted a shared copy")
        } catch {
            XCTAssertEqual(error as? LinkError, LinkError("Shared copies run on your device. This Hub can’t run or stream them."))
        }
        XCTAssertTrue(runner.starts.isEmpty)
        _ = try await restored.liveView(source, of: bot.id, for: owner, supportsViewer: true, mayOpen: { true })
        XCTAssertEqual(runner.starts.map(\.noodletID), [source])
        guard case .noodlet(let opened) = try await laptop.request(.ownNoodlet(id: copy)) else {
            return XCTFail("The same copy should download for on-device use")
        }
        XCTAssertEqual(opened.noodletID, copy)
    }

    func testSharedIndexSurvivesRestartAndServesPartialAndBatchedSlices() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        let owner = try hub.access.addUser(named: "Ada")
        let guest = try hub.access.addUser(named: "Lee")
        hub.access.setAcceptsNoodlets(true)
        let shares = HubNoodletShares(directory: hub.root, access: hub.access, now: Date.init)
        let upload = UUID(), key = LinkIdentity().publicKey
        let bytes = Data(repeating: 42, count: LinkProtocol.chunkSize + 17)
        let data = try payload(UUID(), extra: ["assets/tile": bytes])
        for offset in stride(from: 0, to: data.count, by: LinkProtocol.chunkSize) {
            let part = data.subdata(in: offset..<min(offset + LinkProtocol.chunkSize, data.count))
            let piece = LinkNoodletUpload(id: upload, offset: offset, total: data.count, data: part)
            _ = try await shares.receive(piece, user: owner.id, device: key)
        }
        let copy = try XCTUnwrap(shares.copies.first)
        let restored = HubNoodlets(applets: runner, access: hub.access, directory: hub.root, shared: { _ in [:] }, now: Date.init)
        let opened = try XCTUnwrap(restored.openCopy(copy.id, for: guest))
        XCTAssertEqual(opened.shareOwnerID, owner.id)
        let record = hub.root.appendingPathComponent("SharedNoodlets/\(copy.id.uuidString)/\(copy.revision).files/Index")
        let aside = record.appendingPathExtension("aside")
        try FileManager.default.moveItem(at: record, to: aside)
        let request = LinkNoodletIndexRequest(grant: opened.grant, offset: 0)
        do {
            _ = try await restored.index(request, for: guest.id)
            XCTFail("An unavailable index must fail the read")
        } catch {}
        try FileManager.default.moveItem(at: aside, to: record)
        // Retry on the same Hub and grant without changing the package revision.
        let page = try await restored.index(request, for: guest.id)
        guard case .chunk(let encoded, _) = page else { return XCTFail("Missing file index") }
        let index = try NoodletIndex.verified(encoded, digest: XCTUnwrap(opened.indexDigest),
                                              revision: opened.revision, byteCount: opened.byteCount)
        XCTAssertEqual(index.files.map(\.path), ["assets/tile", "index.html", "noodlet.json"])
        let tile = NoodletIndex.sha256(bytes), html = NoodletIndex.sha256(Data("first".utf8))
        func read(_ parts: [LinkNoodletPart]) async throws -> LinkResponse {
            try await restored.parts(.init(grant: opened.grant, parts: parts), for: guest.id)
        }
        let initial = try await read([.init(id: tile), .init(id: html)])
        XCTAssertEqual(initial, .noodletSlices([.init(id: tile, offset: 0, data: bytes.prefix(LinkProtocol.chunkSize))]))
        let rest = try await read([.init(id: tile, offset: LinkProtocol.chunkSize), .init(id: html)])
        XCTAssertEqual(rest, .noodletSlices([.init(id: tile, offset: LinkProtocol.chunkSize, data: bytes.suffix(17)),
                                            .init(id: html, offset: 0, data: Data("first".utf8))]))
        for bad in [LinkNoodletPart(id: tile, offset: bytes.count), .init(id: String(repeating: "a", count: 64))] {
            do { _ = try await read([.init(id: html), bad]); XCTFail("Accepted invalid part") } catch {}
        }
        XCTAssertEqual(runner.updateCalls, 0)
    }

    func testSharedIndexRevocationAndReplacementLeaveTheOriginalArchiveIntact() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        let owner = try hub.access.addUser(named: "Ada"), guest = try hub.access.addUser(named: "Lee")
        hub.access.setAcceptsNoodlets(true)
        let source = UUID(), key = LinkIdentity().publicKey
        let service = HubNoodlets(applets: runner, access: hub.access, directory: hub.root, shared: { _ in [:] }, now: Date.init)
        func publish(_ version: String) async throws {
            let data = try payload(source, version: version)
            _ = try await service.shares.receive(.init(id: UUID(), offset: 0, total: data.count, data: data),
                                                 user: owner.id, device: key)
        }
        func refused(_ opened: LinkNoodlet, _ version: String, as user: UUID) async {
            let part = LinkNoodletPart(id: NoodletIndex.sha256(Data(version.utf8)))
            do {
                _ = try await service.index(.init(grant: opened.grant, offset: 0), for: user)
                XCTFail("Served a stale or unauthorized index")
            } catch { XCTAssertEqual(error as? LinkError, LinkError(LinkProtocol.noodletForgotten)) }
            do {
                _ = try await service.parts(.init(grant: opened.grant, parts: [part]), for: user)
                XCTFail("Served a stale or unauthorized part")
            } catch { XCTAssertEqual(error as? LinkError, LinkError(LinkProtocol.noodletForgotten)) }
        }
        try await publish("first")
        let id = try XCTUnwrap(service.shares.copies.first?.id)
        let initial = try XCTUnwrap(service.openCopy(id, for: guest))
        await refused(initial, "first", as: owner.id)
        _ = try await service.index(.init(grant: initial.grant, offset: 0), for: guest.id)
        let before = try await service.archive(initial.grant, from: 0, for: guest.id)
        try await publish("second")
        await refused(initial, "first", as: guest.id)
        let after = try await service.archive(initial.grant, from: 0, for: guest.id)
        XCTAssertEqual(after.0, before.0)
        XCTAssertEqual(after.1, before.1)
        let next = try XCTUnwrap(service.openCopy(id, for: guest))
        _ = try await service.index(.init(grant: next.grant, offset: 0), for: guest.id)
        try service.shares.withdraw(id, user: owner)
        await refused(next, "second", as: guest.id)
        XCTAssertEqual(runner.updateCalls, 0)
    }

    func testSharingTheSameRevisionBackfillsAnArchiveOnlyCopy() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        let owner = try hub.access.addUser(named: "Ada")
        hub.access.setAcceptsNoodlets(true)
        let data = try payload(UUID()), key = LinkIdentity().publicKey
        func publish(to shares: HubNoodletShares) async throws {
            let upload = LinkNoodletUpload(id: UUID(), offset: 0, total: data.count, data: data)
            _ = try await shares.receive(upload, user: owner.id, device: key)
        }
        let shares = HubNoodletShares(directory: hub.root, access: hub.access, now: Date.init)
        try await publish(to: shares)
        let copy = try XCTUnwrap(shares.copies.first)
        // Recreate the earlier catalog, which kept only the compressed archive and saves.
        let folder = hub.root.appendingPathComponent("SharedNoodlets")
        let catalog = folder.appendingPathComponent("Copies.json")
        var records = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [[String: Any]])
        records[0]["indexDigest"] = nil
        try JSONSerialization.data(withJSONObject: records).write(to: catalog)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("\(copy.id)/\(copy.revision).files"))
        let service = HubNoodlets(applets: runner, access: hub.access, directory: hub.root, shared: { _ in [:] }, now: Date.init)
        let old = try XCTUnwrap(service.openCopy(copy.id, for: owner))
        XCTAssertNil(old.indexDigest)
        let before = try await service.archive(old.grant, from: 0, for: owner.id)
        try await publish(to: service.shares)
        let updated = try XCTUnwrap(service.openCopy(copy.id, for: owner))
        XCTAssertEqual(updated.indexDigest, copy.indexDigest)
        _ = try await service.index(.init(grant: updated.grant, offset: 0), for: owner.id)
        let after = try await service.archive(updated.grant, from: 0, for: owner.id)
        XCTAssertEqual(after.0, before.0)
        XCTAssertEqual(after.1, before.1)
    }

    func testNoodletSharingStagingLimitsAndRestart() async throws {
        let hub = try TestHub(self, applets: Runner())
        let owner = try hub.access.addUser(named: "Ada")
        hub.access.setAcceptsNoodlets(true)
        var now = Date()
        let shares = HubNoodletShares(directory: hub.root, access: hub.access, now: { now })
        let key = LinkIdentity().publicKey
        let source = UUID(), id = UUID()
        let data = try payload(source)
        func send(_ bytes: Data, _ offset: Int = 0, total: Int? = nil, upload: UUID? = nil) async throws -> Bool {
            let piece = LinkNoodletUpload(id: upload ?? id, offset: offset, total: total ?? bytes.count, data: bytes)
            return try await shares.receive(piece, user: owner.id, device: key)
        }
        func reject(_ bytes: Data, _ offset: Int = 0, total: Int? = nil, upload: UUID? = nil, line: UInt = #line) async {
            do { _ = try await send(bytes, offset, total: total, upload: upload); XCTFail("Accepted invalid input", line: line) } catch {}
        }
        await reject(data, total: LinkNoodletUpload.maximumBytes + 1)
        _ = try await send(data.prefix(8), total: data.count)
        let other = LinkIdentity().publicKey, replacement = UUID()
        do {
            _ = try await shares.receive(.init(id: UUID(), offset: 0, total: data.count, data: data), user: owner.id, device: other)
            XCTFail("The other device interrupted the upload")
        } catch {}
        _ = try await send(data.prefix(8), total: data.count, upload: replacement)
        await reject(data.dropFirst(8), 8, total: data.count)
        let complete = try await send(data.dropFirst(8), 8, total: data.count, upload: replacement)
        XCTAssertTrue(complete)
        try shares.withdraw(XCTUnwrap(shares.copies.first?.id), user: owner)
        _ = try await send(data.prefix(8), total: data.count)
        await reject(Data(), 8, total: data.count)
        _ = try await send(data.prefix(8), total: data.count)
        await reject(data.dropFirst(9), 9, total: data.count)
        _ = try await send(data.prefix(8), total: data.count)
        shares.disconnected(key)
        await reject(data.dropFirst(8), 8, total: data.count)
        _ = try await send(data.prefix(8), total: data.count)
        now.addTimeInterval(301)
        await reject(data.dropFirst(8), 8, total: data.count)
        for path in ["../escape", "/outside", "C:/file", "INDEX.html", "hidden/../outside", "a\\b"] {
            await reject(try payload(source, extra: [path: Data()]))
        }
        XCTAssertTrue(shares.copies.isEmpty)
        let plan = try hub.access.addPlan(named: "Small")
        hub.access.move(owner, to: plan)
        hub.access.setNoodletByteLimit(1, in: plan)
        await reject(data)
        hub.access.setNoodletByteLimit(1 << 20, in: plan)
        _ = try await send(data)
        let copy = try XCTUnwrap(shares.copies.first)
        let again = HubNoodletShares(directory: hub.root, access: hub.access, now: { now })
        XCTAssertEqual(again.copies.first?.id, copy.id)
        try again.withdraw(copy.id, user: owner)
        XCTAssertTrue(again.copies.isEmpty)
    }
}
#endif

#if os(macOS) || os(Linux)
extension HubPlayTests {
    func testRealUploadHelperAcrossLoopback() async throws {
        let runner = Runner(), hub = try TestHub(self, applets: runner)
        hub.access.setAcceptsNoodlets(true)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Owner")
        let guest = try hub.access.addUser(named: "Guest")
        let phone = try await hub.device("phone", of: owner)
        let laptop = try await hub.device("laptop", of: guest)
        let source = UUID()
        let bytes = try payload(source, extra: ["more.txt": Data(repeating: 7, count: LinkProtocol.chunkSize)])
        var progress = [Double]()
        do {
            try await LinkNoodletUpload.send(bytes, request: { request in
                if !progress.isEmpty { throw CancellationError() }
                return try await phone.request(request)
            }, progress: { progress.append($0) })
            XCTFail("Expected interruption")
        } catch is CancellationError {}
        XCTAssertEqual(progress.count, 1)
        guard case .noodlets(let before, _, _) = try await laptop.request(.noodlets) else { return XCTFail() }
        XCTAssertTrue(before.isEmpty)
        try await LinkNoodletUpload.send(bytes, request: { try await phone.request($0) }, progress: { progress.append($0) })
        XCTAssertEqual(progress.count, 3)
        XCTAssertEqual(progress[0], progress[1])
        XCTAssertEqual(progress.last, 1)
        guard case .noodlets(let after, _, _) = try await laptop.request(.noodlets) else { return XCTFail() }
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?.share?.sourceID, source)
    }
}
#endif
