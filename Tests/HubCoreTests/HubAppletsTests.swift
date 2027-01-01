// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import BrowserBridge
import ComputerBridge
import Foundation
import HubCore
import HubLink
import HubMac
import NoodleCore
import NoodleHubClient
import XCTest

/// Noodlets a Hub bot links to open live for its owner, and only those it made: a noodlet is the
/// bot's whose folder it came from. Applet keeps its own copy and does not decide this.
@MainActor final class HubAppletsTests: XCTestCase {
    /// Noodle Applet on the Hub's Mac, as far as the Hub can tell.
    final class FakeApplet: @unchecked Sendable {
        private let lock = NSLock()
        let session = UUID()
        var questions: [AppletPermissionQuestion] = []
        var decisions: [Bool] = []
        var controls: Gamepad?
        /// Each noodlet's manifest category.
        var categories: [UUID: String] = [:]
        private(set) var opened: [UUID] = []
        /// What Applet lists for its own person: everyone's.
        var items: [AppletItem] = []
        /// The noodlets asked for as opened by a person.
        private(set) var openedByPeople: [UUID] = []
        /// The folder each noodlet came from.
        var sources: [UUID: String] = [:]
        /// What each noodlet's manifest asks for.
        var permissions: [UUID: [String: String]] = [:]
        /// What a noodlet's files archive to, larger than one piece.
        let archive = Data((0..<1_500_000).map { UInt8(truncatingIfNeeded: $0) })
        /// The size of the noodlet's files, unpacked.
        let filesSize = 2_000_000
        /// How many more reads of its archive find it still being written.
        var packingReads = 0
        private(set) var calls: [(UUID?, NoodletStoreCall)] = []
        /// Whom each request was made for, in order.
        private(set) var asked: [(AppletOperation, String?)] = []

        func call(_ request: AppletRequest) -> AppletResponse {
            lock.withLock {
                asked.append((request.operation, request.owner))
                if request.forPerson == true, let id = request.noodletID { openedByPeople.append(id) }
                var response = AppletResponse()
                switch request.operation {
                case .permissionQuestions:
                    if let answer = request.permissionAnswer {
                        guard let i = questions.firstIndex(where: { $0.agentID == request.agentID && $0.id == answer.id }) else {
                            return AppletResponse(error: "Expired")
                        }
                        questions.remove(at: i)
                        decisions.append(answer.allow)
                    }
                    response.permissionQuestions = questions
                case .archive:
                    response.artifactID = session
                    response.revision = "r1"
                    response.byteCount = filesSize
                    response.manifest = NoodletManifest(title: "Counter")
                case .artifact:
                    let offset = request.offset ?? 0
                    if packingReads > 0 {
                        packingReads -= 1
                        response.data = Data()
                        response.done = false
                        return response
                    }
                    response.data = archive.subdata(in: offset..<min(archive.count, offset + 1_048_576))
                    response.done = offset + (response.data?.count ?? 0) >= archive.count
                    response.byteCount = archive.count
                case .store:
                    calls.append((request.noodletID, request.store!))
                    response.stored = .text("kept")
                case .open:
                    if request.viewer != nil { response.features = [AppletResponse.viewerFeature] }
                    opened.append(request.noodletID ?? UUID())
                    response.sessionID = session
                    response.controls = controls
                case .list:
                    response.features = [SurfaceSocket.feature]
                    response.items = items
                case .info:
                    response.features = [AppletResponse.viewerFeature]
                    // As Noodle Applet: pictures are for the Hub itself, never a request made for a bot.
                    if request.includePreview == true, request.owner != nil {
                        return AppletResponse(error: "Preview access is reserved for the Noodle interface.")
                    }
                    response.title = "Counter"
                    response.sourcePath = request.noodletID.flatMap { sources[$0] }
                    response.permissions = request.noodletID.flatMap { permissions[$0] }
                    response.category = request.noodletID.flatMap { categories[$0] }
                    response.controls = controls
                    if request.includePreview == true { response.data = Data("picture".utf8); response.mediaType = "image/png" }
                default:
                    break
                }
                return response
            }
        }
    }

    private struct Fixture {
        let hub: Hub
        let ada: HubUser
        let device: HubPairing
        let applet: FakeApplet
        let surfaces: FakeSurfaces
        let link: HubLinkService
        let root: URL
    }

    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-applets-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let applet = FakeApplet(), surfaces = FakeSurfaces(width: 640), browser = HubBrowsersTests.FakeBrowser()
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil,
                      computer: { try HubComputersTests.FakeComputer().call($0) },
                      browser: { try browser.call($0) }, applet: { applet.call($0) },
                      surfaces: SurfaceOpeners(computer: { _ in try surfaces.open("computer") },
                                               browser: { _ in try surfaces.open("browser") },
                                               applet: { try surfaces.open($0.sessionID!.uuidString) }))
        try hub.repository.prepare()
        let family = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: family)
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: family)
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, bots: hub.bots,
                                  connections: hub.connections, computers: hub.computers, browsers: hub.browsers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(try link.invite(ada).url().absoluteString)
        return Fixture(hub: hub, ada: ada, device: device, applet: applet, surfaces: surfaces, link: link, root: root)
    }

    private func item(_ title: String, by bot: UUID?) throws -> AppletItem {
        var item = AppletItem(path: "/\(title).noodlet", title: title, runtime: "html")
        item.noodletID = UUID()
        item.manifest = NoodletManifest(title: title)
        item.bot = bot?.uuidString.lowercased()
        return item
    }

    func testOnlyTheOwnerCanSeeAndDecideALiveAppletPermission() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let grace = try f.hub.access.addUser(named: "Grace")
        _ = try f.hub.bots.share(bot.id, with: [grace.id], for: f.ada)
        let guest = HubPairing(directory: f.root.appendingPathComponent("Guest"), deviceName: "Guest")
        await guest.join(try f.link.invite(grace).url().absoluteString)
        let id = UUID()
        f.applet.questions = [.init(id: id, agentID: bot.id, title: "Clouds", text: "Camera", macOnly: false)]
        await f.hub.applets.refreshPermissionQuestions()
        guard case .bots(let owned) = try await f.device.request(.bots), case .bots(let shared) = try await guest.request(.bots) else {
            return XCTFail("Missing bots")
        }
        XCTAssertEqual(owned.first?.permissionQuestions?.first?.id, id)
        XCTAssertNil(shared.first?.permissionQuestions)
        XCTAssertTrue(f.hub.bots.pendingApprovalIDs(of: f.ada.id).contains(id))
        XCTAssertFalse(f.hub.bots.pendingApprovalIDs(of: grace.id).contains(id))
        let reply = LinkRequest.decideNoodletPermission(botID: bot.id, questionID: id, allow: true)
        let attack = try? await guest.request(reply)
        XCTAssertNil(attack)
        f.hub.access.setOffers(.noodlets, false)
        let disabled = try? await f.device.request(reply)
        XCTAssertNil(disabled)
        XCTAssertFalse(f.hub.bots.pendingApprovalIDs(of: f.ada.id).contains(id))
        f.hub.access.setOffers(.noodlets, true)
        let answer = try await f.device.request(reply)
        XCTAssertEqual(answer, .done)
        XCTAssertFalse(f.hub.bots.pendingApprovalIDs(of: f.ada.id).contains(id))
        let replay = try? await f.device.request(reply)
        XCTAssertNil(replay)
        XCTAssertEqual(f.applet.decisions, [true])
    }

    /// Someone's own noodlets are listed and opened with no card: those their bots made, never another person's, nor what
    /// is only on the Hub's Mac.
    func testPeopleListAndOpenTheirOwnNoodletsWithNoCard() async throws {
        let f = try await fixture()
        let alfred = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let grace = try f.hub.access.addUser(named: "Grace")
        f.hub.access.move(grace, to: try XCTUnwrap(f.hub.access.plans.first { $0.name == "Family" }))
        let hers = try f.hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "claude-code"), for: grace)
        var mine = try item("Mine", by: alfred.id)
        mine.openedAt = Date(timeIntervalSince1970: 1000)
        mine.pictureRevision = "1"
        mine.clipID = UUID()
        mine.clipRevision = "2"
        let theirs = try item("Hers", by: hers.id), macs = try item("The Mac's", by: nil)
        f.applet.items = [mine, theirs, macs]

        guard case .status(let status) = try await f.device.request(.status) else { return XCTFail("no status") }
        XCTAssertTrue(status.hasLibrary)
        guard case .noodlets(let listed, _, _) = try await f.device.request(.noodlets) else { return XCTFail("no noodlets") }
        XCTAssertEqual(listed, [LinkKeptNoodlet(id: mine.noodletID!, manifest: listed[0].manifest, botID: alfred.id,
                                                openedAt: mine.openedAt, pictureRevision: "1", clipRevision: "2", hasControls: false)])

        let (channel, _) = try await f.device.firstSurfacePackets(.openOwn(.noodlet(mine.noodletID!)))
        channel.cancel()
        XCTAssertEqual(f.applet.opened, [mine.noodletID!])
        guard case .noodlet(let readied) = try await f.device.request(.ownNoodlet(id: mine.noodletID!)) else { return XCTFail("not readied") }
        XCTAssertEqual(readied.noodletID, mine.noodletID)
        guard case .chunk(let piece, _) = try await f.device.request(.noodletArchive(grant: readied.grant, offset: 0)) else { return XCTFail("no files") }
        XCTAssertFalse(piece.isEmpty)
        XCTAssertEqual(f.applet.openedByPeople, [mine.noodletID!, mine.noodletID!])
        guard case .picture(let picture) = try await f.device.request(.picture(.noodlet(mine.noodletID!))) else { return XCTFail("no picture") }
        XCTAssertEqual(picture, Data("picture".utf8))
        guard case .chunk(_, let total) = try await f.device.request(.noodletClip(id: mine.noodletID!, offset: 0)) else { return XCTFail("no video") }
        XCTAssertEqual(total, f.applet.archive.count)

        for other in [theirs, macs] {
            for request in [LinkRequest.ownNoodlet(id: other.noodletID!), .picture(.noodlet(other.noodletID!)), .noodletClip(id: other.noodletID!, offset: 0)] {
                do { _ = try await f.device.request(request); XCTFail("\(other.title): \(request)") }
                catch { XCTAssertEqual(error.localizedDescription, "That noodlet is not yours or no longer exists.") }
            }
            let refused = try? await f.device.firstSurfacePackets(.openOwn(.noodlet(other.noodletID!)))
            XCTAssertNil(refused)
        }
        XCTAssertEqual(f.applet.opened, [mine.noodletID!])

        // Her bot goes to someone else: what she had opened stops with it.
        f.hub.access.setOwner(grace, ofBot: alfred.id)
        do { _ = try await f.device.request(.noodletArchive(grant: readied.grant, offset: 0)); XCTFail("kept a noodlet she lost") }
        catch { XCTAssertEqual(error.localizedDescription, LinkProtocol.noodletForgotten) }
        guard case .noodlets(let left, _, _) = try await f.device.request(.noodlets) else { return XCTFail("no noodlets") }
        XCTAssertEqual(left, [])
    }

    /// Someone a bot is shared with has in their Library the noodlets it shared with them, not the others it made, for as
    /// long as it is shared with them, and is not told when its owner opened one.
    func testNoodletsABotSharedWithSomeoneAreInTheirLibrary() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let grace = try f.hub.access.addUser(named: "Grace")
        _ = try f.hub.bots.share(bot.id, with: [grace.id], for: f.ada)
        let graces = try XCTUnwrap(try f.hub.bots.bots(for: grace).first)
        let device = HubPairing(directory: f.root.appendingPathComponent("Grace"), deviceName: "Grace")
        await device.join(try f.link.invite(grace).url().absoluteString)
        var shared = try item("Shared", by: bot.id)
        shared.openedAt = Date(timeIntervalSince1970: 100)
        let kept = try item("Kept", by: bot.id), typed = try item("Typed", by: bot.id)
        f.applet.items = [shared, kept, typed]
        for item in f.applet.items { f.applet.sources[item.noodletID!] = folder(of: bot, f).appendingPathComponent("Counter.noodlet").path }
        _ = try post(shared.noodletID!, in: graces, byBot: true, hub: f.hub)
        _ = try post(typed.noodletID!, in: graces, byBot: false, hub: f.hub)

        guard case .noodlets(let listed, _, _) = try await device.request(.noodlets) else { return XCTFail("no noodlets") }
        XCTAssertEqual(listed.map(\.id), [shared.noodletID!])
        XCTAssertEqual(listed.first?.botID, bot.id)
        XCTAssertNil(listed.first?.openedAt)
        guard case .picture(let picture) = try await device.request(.picture(.noodlet(shared.noodletID!))) else { return XCTFail("no picture") }
        XCTAssertEqual(picture, Data("picture".utf8))
        do { _ = try await device.request(.ownNoodlet(id: kept.noodletID!)); XCTFail("opened what was not shared") } catch {}
        guard case .noodlet(let readied) = try await device.request(.ownNoodlet(id: shared.noodletID!)) else { return XCTFail("not readied") }
        _ = try await device.request(.noodletArchive(grant: readied.grant, offset: 0))
        XCTAssertEqual(f.applet.openedByPeople, [])
        let (channel, _) = try await device.firstSurfacePackets(.openOwn(.noodlet(shared.noodletID!)))

        _ = try f.hub.bots.share(bot.id, with: [], for: f.ada)
        let closed = await ends(channel)
        XCTAssertTrue(closed)
        do { _ = try await device.request(.noodletArchive(grant: readied.grant, offset: 0)); XCTFail("still answered") } catch {}
        guard case .noodlets(let left, _, _) = try await device.request(.noodlets) else { return XCTFail("no noodlets") }
        XCTAssertEqual(left, [])
    }

    /// The Hub keeps what someone pinned in its space, noodlets among their bots and in their order, for all their devices;
    /// nobody pins what is not theirs.
    func testNoodletsArePinnedAmongTheBots() async throws {
        let f = try await fixture()
        let alfred = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let mine = try item("Mine", by: alfred.id), macs = try item("The Mac's", by: nil)
        f.applet.items = [mine, macs]
        guard case .browser(let browser) = try await f.device.request(.createBrowser(LinkBrowserDraft(name: "Work"))) else { return XCTFail("no browser") }
        for id in [mine.noodletID!, alfred.conversationID, browser.id] { _ = try await f.device.request(.pin(LinkPin(conversationID: id, pinned: true))) }
        for other in [macs.noodletID!, UUID()] {
            do { _ = try await f.device.request(.pin(LinkPin(conversationID: other, pinned: true))); XCTFail("pinned what is not hers") } catch {}
        }

        let mirror = HubMirror(pairing: f.device, repository: WorkspaceRepository(rootURL: f.root.appendingPathComponent("Local")),
                               directory: f.root.appendingPathComponent("Mirror"))
        await f.device.refresh()
        try await mirror.sync()
        try await mirror.refreshBrowsers()
        XCTAssertEqual(mirror.pins, [mine.noodletID!, alfred.conversationID, browser.id])
        try await mirror.arrangePins([browser.id, mine.noodletID!, alfred.conversationID])
        try await mirror.setPinned(false, alfred.conversationID)
        XCTAssertEqual(mirror.pins, [browser.id, mine.noodletID!])
        try await mirror.sync()
        try await mirror.refreshBrowsers()
        XCTAssertEqual(mirror.pins, [browser.id, mine.noodletID!], "As the Hub keeps them")
    }

    /// Once the Hub stops offering noodlets their list is empty, and devices hear to ask again.
    func testNoodletsNotOfferedAreNotListed() async throws {
        let f = try await fixture()
        let alfred = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        f.applet.items = [try item("Mine", by: alfred.id)]
        let library = HubLibrary(pairing: f.device)
        await f.device.refresh()
        try await library.refresh()
        XCTAssertEqual(library.noodlets.map(\.botID), [alfred.id])
        XCTAssertEqual(library.listings(computers: [], browsers: []) { $0 }.map(\.title), ["Mine"])
        var chess = try item("Chess", by: alfred.id), keys = try item("Keys", by: alfred.id)
        chess.manifest?.category = "games"
        keys.manifest?.controls = Gamepad(buttons: [Gamepad.Button(key: "space")])
        f.applet.items += [chess, keys]
        try await library.refresh()
        let listings = library.listings(computers: [], browsers: []) { $0 }
        XCTAssertEqual(listings.filter(\.isGame).map(\.title), ["Chess", "Keys"])
        XCTAssertEqual(listings.map(\.hasControls), [false, false, true])
        XCTAssertEqual(listings.map(\.playCategory), [nil, nil, "games"])
        XCTAssertEqual(HubLibrary(pairing: f.device).noodlets, library.noodlets, "Kept for when the Hub is away")
        f.hub.access.setOffers(.noodlets, false)
        try await library.refresh()
        XCTAssertEqual(library.noodlets, [])
    }

    /// Posts a noodlet link into a conversation, as the bot or as its owner.
    private func post(_ noodlet: UUID, in bot: LinkBot, byBot: Bool, hub: Hub) throws -> UUID {
        let link = try hub.repository.importLinkAttachment(NoodletLink.url(for: noodlet), into: bot.conversationID)
        if byBot {
            _ = try hub.repository.sendAgentMessage(agentID: bot.id, conversationID: bot.conversationID, body: "Game", attachmentIDs: [link.id])
        } else {
            _ = try hub.repository.sendUserMessage(conversationID: bot.conversationID, body: "Game", attachmentIDs: [link.id])
        }
        return link.id
    }

    /// A noodlet as a bot makes one: from a package in `folder`.
    private func made(in folder: URL, _ f: Fixture) -> UUID {
        let noodlet = UUID()
        f.applet.sources[noodlet] = folder.appendingPathComponent("Counter.noodlet").path
        return noodlet
    }

    private func folder(of bot: LinkBot, _ f: Fixture) -> URL { f.hub.repository.directory(forAgentID: bot.id) }

    private func opens(_ attachment: UUID, in bot: LinkBot, _ f: Fixture) async -> Bool {
        guard let channel = try? await f.device.channel(.openSurface(conversationID: bot.conversationID, attachmentID: attachment)) else { return false }
        defer { channel.cancel() }
        do {
            for try await frame in channel.frames { if case .packets? = LinkSurface.message(frame) { return true } }
        } catch {}
        return false
    }

    /// A bot's own command reaches Noodle Applet through the Hub, asked for as that bot, for as long as it has the tool.
    func testABotUsesNoodletsThroughTheHub() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-applet-tool-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let applet = FakeApplet(), (runtime, _) = try fakeRuntime()
        let hub = Hub(root: root, messenger: nil, applet: { applet.call($0) }, runtime: runtime)
        try hub.repository.prepare()
        let bot = try hub.repository.createAgent(named: "Kai").agent
        try hub.bots.start()
        defer { hub.bots.stop() }
        // As when Noodle Applet is installed on the Hub's Mac.
        hub.applets.onGrantsChange?([bot.id: [AppletToolGrant.id]])
        let workspace = hub.repository.directory(for: bot)
        let list: @Sendable () async throws -> Data = {
            try await Task.detached {
                try ToolBridgeClient.request(.call, provider: "applet", tool: "list", arguments: Data("{}".utf8),
                                             workspace: workspace, currentDirectory: workspace)
            }.value
        }
        let answer = try JSONSerialization.jsonObject(with: try await list()) as? [String: Any]
        XCTAssertNotEqual(answer?["isError"] as? Bool, true, "\(answer ?? [:])")
        let owners = applet.asked.filter { $0.0 == .list && $0.1 != nil }.map { $0.1?.lowercased() }
        XCTAssertEqual(owners, [bot.id.uuidString.lowercased()])

        hub.applets.onGrantsChange?([:])
        do {
            _ = try await list()
            XCTFail("A bot without the tool reached Noodle Applet")
        } catch {}
    }

    func testANoodletItsBotSharedOpensLiveAndTakesInput() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let noodlet = made(in: folder(of: bot, f), f)
        let link = try post(noodlet, in: bot, byBot: true, hub: f.hub)

        let (channel, packets) = try await f.device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: link))
        defer { channel.cancel() }
        XCTAssertEqual(packets.first?.width, 640)
        XCTAssertEqual(f.applet.opened, [noodlet])
        channel.send(LinkSurface.control(.input(.text("go"))))
        await waitUntil { !f.surfaces.inputs.isEmpty }
        XCTAssertEqual(f.surfaces.inputs.map(\.view), [f.applet.session.uuidString])
        XCTAssertEqual(f.surfaces.inputs.map(\.input), [.text("go")])
    }

    /// Someone a bot is shared with opens the noodlets it shares with them, but never the owner's
    /// computers or browsers, even through a link the bot posted in their conversation.
    func testSomeoneABotIsSharedWithOpensItsNoodletsButNotItsComputersOrBrowsers() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let grace = try f.hub.access.addUser(named: "Grace")
        _ = try f.hub.bots.share(bot.id, with: [grace.id], for: f.ada)
        let graces = try XCTUnwrap(try f.hub.bots.bots(for: grace).first)
        let device = HubPairing(directory: FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-grace-\(UUID())"),
                                deviceName: "Grace")
        addTeardownBlock { try? FileManager.default.removeItem(at: device.directory) }
        await device.join(try f.link.invite(grace).url().absoluteString)

        // Sharing the bot with Grace does not let her open a card in Ada's conversation with it.
        let privateCard = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        let source = LinkSource.card(conversationID: bot.conversationID, attachmentID: privateCard)
        let denied = try? await device.firstSurfacePackets(source.surface)
        denied?.0.cancel()
        XCTAssertNil(denied)
        XCTAssertTrue(f.applet.opened.isEmpty)

        let noodlet = try post(made(in: folder(of: bot, f), f), in: graces, byBot: true, hub: f.hub)
        let (channel, packets) = try await device.firstSurfacePackets(.openSurface(conversationID: graces.conversationID, attachmentID: noodlet))
        channel.cancel()
        XCTAssertEqual(packets.first?.width, 640)

        let computer = try await f.hub.computers.create(ComputerDraft(template: "ubuntu", name: "Workbench"), for: f.ada)
        try f.hub.computers.assign([computer.id], to: bot.id, for: f.ada)
        let browser = try await f.hub.browsers.create(BrowserDraft(name: "Work"), for: f.ada)
        try f.hub.browsers.assign([browser.id], to: bot.id, for: f.ada)
        for url in [ComputerLink.url(computer: computer.id, terminal: UUID(), view: "terminal"),
                    BrowserLink.url(browser: browser.id, tab: UUID())] {
            // The same link opens for the owner, so it is Grace who is refused, not the link.
            for (conversation, opener, opens) in [(bot.conversationID, f.device, true), (graces.conversationID, device, false)] {
                let link = try f.hub.repository.importLinkAttachment(url, into: conversation, card: LinkCard(title: "Live"))
                _ = try f.hub.repository.sendAgentMessage(agentID: bot.id, conversationID: conversation, body: "Look",
                                                           attachmentIDs: [link.id])
                let opened = try? await opener.firstSurfacePackets(.openSurface(conversationID: conversation, attachmentID: link.id))
                opened?.0.cancel()
                XCTAssertEqual(opened != nil, opens, "\(url)")
            }
        }
    }

    /// Unsharing or archiving a bot cuts someone off at once: the noodlets of it they opened stop
    /// answering, and one they watch live closes.
    func testUnsharingOrArchivingClosesWhatSomeoneOpened() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let grace = try f.hub.access.addUser(named: "Grace")
        let device = HubPairing(directory: FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-grace-\(UUID())"),
                                deviceName: "Grace")
        addTeardownBlock { try? FileManager.default.removeItem(at: device.directory) }
        await device.join(try f.link.invite(grace).url().absoluteString)

        for cutOff in ["archive", "unshare"] {
            _ = try f.hub.bots.share(bot.id, with: [grace.id], for: f.ada)
            let graces = try XCTUnwrap(try f.hub.bots.bots(for: grace).first)
            let link = try post(made(in: folder(of: bot, f), f), in: graces, byBot: true, hub: f.hub)
            guard case .noodlet(let opened) = try await device.request(.noodlet(conversationID: graces.conversationID, attachmentID: link)) else {
                return XCTFail("not opened")
            }
            _ = try await device.request(.noodletArchive(grant: opened.grant, offset: 0))
            let (channel, _) = try await device.firstSurfacePackets(.openSurface(conversationID: graces.conversationID, attachmentID: link))

            if cutOff == "archive" {
                try f.hub.bots.setArchived(true, id: bot.id, for: f.ada)
            } else {
                _ = try f.hub.bots.share(bot.id, with: [], for: f.ada)
            }
            let closed = await ends(channel)
            XCTAssertTrue(closed, "The live view stayed open after \(cutOff)")
            for request in [LinkRequest.noodletArchive(grant: opened.grant, offset: 0),
                            .noodletCall(LinkNoodletCall(grant: opened.grant, id: UUID(), offset: 0, total: 2, data: Data([1, 2])))] {
                do {
                    _ = try await device.request(request)
                    XCTFail("A noodlet still answered after \(cutOff)")
                } catch {}
            }
            if cutOff == "archive" { try f.hub.bots.setArchived(false, id: bot.id, for: f.ada) }
        }
    }

    /// Whether a live view ends within ten seconds.
    private func ends(_ channel: LinkChannel) async -> Bool {
        let start = Date()
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            channel.cancel()
        }
        defer { timeout.cancel() }
        do { for try await _ in channel.frames {} } catch {}
        return Date().timeIntervalSince(start) < 9.5
    }

    /// A game's controls come down before its video, so the phone shows them from the start.
    func testANoodletsControlsReachThePhone() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let controls = Gamepad(pads: [Gamepad.Pad(left: "left", right: "right")], buttons: [Gamepad.Button(key: "space")])
        f.applet.controls = controls
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        let channel = try await f.device.channel(.openSurface(conversationID: bot.conversationID, attachmentID: link))
        defer { channel.cancel() }
        var received: [Gamepad] = []
        for try await frame in channel.frames {
            if case .controls(let gamepad)? = LinkSurface.message(frame) { received.append(gamepad) }
            if case .packets? = LinkSurface.message(frame) { break }
        }
        XCTAssertEqual(received, [controls])
        channel.send(LinkSurface.control(.input(.hold(key: "space", pressed: true))))
        await waitUntil { !f.surfaces.inputs.isEmpty }
        XCTAssertEqual(f.surfaces.inputs.map(\.input), [.hold(key: "space", pressed: true)])
    }

    /// A click is a press and a release; if the release overtook the press, the page would
    /// think the button stayed down and take no more clicks.
    func testInputReachesTheNoodletInTheOrderItWasSent() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let noodlet = made(in: folder(of: bot, f), f)
        let link = try post(noodlet, in: bot, byBot: true, hub: f.hub)
        let (channel, _) = try await f.device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: link))
        defer { channel.cancel() }
        let click: [SurfaceInput] = [.pointer(.down, x: 5, y: 5), .pointer(.up, x: 5, y: 5), .text("go")]
        click.forEach { channel.send(LinkSurface.control(.input($0))) }
        await waitUntil { f.surfaces.inputs.count == click.count }
        XCTAssertEqual(f.surfaces.inputs.map(\.input), click)
    }

    /// However the bot links to a noodlet from its folder, in its reply or by presenting it, it opens.
    func testANoodletFromItsBotsFolderOpensFromAPlainLink() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Kai", provider: "claude-code"), for: f.ada)
        let noodlet = made(in: folder(of: bot, f).appendingPathComponent("apps"), f)
        let link = try post(noodlet, in: bot, byBot: true, hub: f.hub)
        let opened = await opens(link, in: bot, f)
        XCTAssertTrue(opened, "a noodlet its bot made did not open")
    }

    /// Starting what a view shows can take longer than a request may wait, so the view opens at
    /// once; if what it shows then cannot start, the device still hears why.
    func testAViewThatCannotStartSaysWhy() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Kai", provider: "claude-code"), for: f.ada)
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        f.surfaces.refusal = "The noodlet stopped."
        let channel = try await f.device.channel(.openSurface(conversationID: bot.conversationID, attachmentID: link))
        defer { channel.cancel() }
        var reason: String?
        for try await frame in channel.frames {
            if case .failed(let why)? = LinkSurface.message(frame) { reason = why; break }
        }
        XCTAssertEqual(reason, "The noodlet stopped.")
    }

    /// A phone has no Applet of its own, so a noodlet's card asks the Hub for its picture, with
    /// the same rule as opening it.
    func testANoodletCardGetsItsPictureFromTheHub() async throws {
        let f = try await fixture()
        let kai = try f.hub.bots.create(LinkBotDraft(name: "Kai", provider: "claude-code"), for: f.ada)
        let eli = try f.hub.bots.create(LinkBotDraft(name: "Eli", provider: "claude-code"), for: f.ada)
        let own = try post(made(in: folder(of: kai, f), f), in: kai, byBot: true, hub: f.hub)
        let borrowed = try post(made(in: folder(of: eli, f), f), in: kai, byBot: true, hub: f.hub)
        let picture = try await f.device.request(.linkPreview(conversationID: kai.conversationID, attachmentID: own))
        XCTAssertEqual(picture, .picture(Data("picture".utf8)))
        do {
            _ = try await f.device.request(.linkPreview(conversationID: kai.conversationID, attachmentID: borrowed))
            XCTFail("another bot's noodlet showed its picture")
        } catch { XCTAssertEqual(error.localizedDescription, "That noodlet is not this bot's.") }
    }

    func testSharedNoodletCardResolvesTitleAndPreviewWithoutOpening() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let applet = FakeApplet()
        let hub = Hub(root: root, messenger: nil, applet: { applet.call($0) })
        try hub.repository.prepare()
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan)
        let user = try hub.access.addUser(named: "Ada")
        hub.access.move(user, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "claude-code"), for: user)
        let noodlet = UUID()
        applet.sources[noodlet] = hub.repository.directory(forAgentID: bot.id).appendingPathComponent("Counter.noodlet").path
        let attachment = try post(noodlet, in: bot, byBot: true, hub: hub)
        let card = try await hub.bots.card(of: attachment, in: bot.conversationID, for: user)
        XCTAssertEqual(card?.title, "Counter")
        XCTAssertEqual(card?.image, Data("picture".utf8))
        XCTAssertTrue(applet.opened.isEmpty)
        XCTAssertEqual(card?.isGame, false)
        XCTAssertEqual(card?.hasControls, false)
        applet.categories[noodlet] = "games"
        let categorised = try await hub.bots.card(of: attachment, in: bot.conversationID, for: user)
        XCTAssertEqual(categorised?.isGame, true)
        XCTAssertEqual(categorised?.hasControls, false)
        applet.categories[noodlet] = nil
        applet.controls = Gamepad(buttons: [Gamepad.Button(key: "space")])
        let controlled = try await hub.bots.card(of: attachment, in: bot.conversationID, for: user)
        XCTAssertEqual(controlled?.isGame, true)
        XCTAssertEqual(controlled?.hasControls, true)
        applet.sources[noodlet] = root.appendingPathComponent("SomeoneElse/Counter.noodlet").path
        do {
            _ = try await hub.bots.card(of: attachment, in: bot.conversationID, for: user)
            XCTFail("another bot's noodlet exposed its card")
        } catch { XCTAssertEqual(error.localizedDescription, "That noodlet is not this bot's.") }
    }

    /// A device running a noodlet itself fetches its files, and its page's calls on data and
    /// secrets come back to the noodlet here, a large one in pieces.
    func testANoodletItsBotSharedRunsOnTheDevice() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let noodlet = made(in: folder(of: bot, f), f)
        let link = try post(noodlet, in: bot, byBot: true, hub: f.hub)
        guard case .noodlet(let readied) = try await f.device.request(.noodlet(conversationID: bot.conversationID, attachmentID: link))
        else { return XCTFail("no noodlet") }
        XCTAssertEqual(readied.noodletID, noodlet)
        XCTAssertEqual(readied.revision, "r1")
        XCTAssertEqual(try JSONDecoder().decode(NoodletManifest.self, from: readied.manifest).title, "Counter")
        XCTAssertEqual(readied.byteCount, f.applet.filesSize)
        // While Applet still writes the archive, a piece comes back empty, with no size yet.
        f.applet.packingReads = 1
        let early = try await f.device.request(.noodletArchive(grant: readied.grant, offset: 0))
        XCTAssertEqual(early, .chunk(data: Data(), total: 0))
        var files = Data()
        repeat {
            guard case .chunk(let data, let total) = try await f.device.request(.noodletArchive(grant: readied.grant, offset: files.count))
            else { return XCTFail("no piece") }
            XCTAssertEqual(total, f.applet.archive.count)
            files.append(data)
        } while files.count < f.applet.archive.count
        XCTAssertEqual(files, f.applet.archive)

        let call = try JSONEncoder().encode(NoodletStoreCall(operation: "write", path: "a.txt", data: String(repeating: "x", count: 10)))
        let id = UUID(), half = call.count / 2
        let first = try await f.device.request(.noodletCall(LinkNoodletCall(grant: readied.grant, id: id, offset: 0, total: call.count,
                                                                            data: call.prefix(half))))
        XCTAssertEqual(first, .done)
        let last = try await f.device.request(.noodletCall(LinkNoodletCall(grant: readied.grant, id: id, offset: half, total: call.count,
                                                                           data: call.suffix(from: half))))
        guard case .noodletAnswer(let answer) = last else { return XCTFail("no answer") }
        XCTAssertEqual(try JSONDecoder().decode(NoodletValue.self, from: answer), .text("kept"))
        XCTAssertEqual(f.applet.calls.map(\.0), [noodlet])
        XCTAssertEqual(f.applet.calls.map(\.1), [NoodletStoreCall(operation: "write", path: "a.txt", data: String(repeating: "x", count: 10))])
    }

    /// A device from before the Hub answered ahead of packing gets its noodlet once the archive is
    /// written, with the archive's size, as it always did.
    func testAnOlderDeviceGetsTheNoodletOnceItIsPacked() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        f.applet.packingReads = 1
        var request = try JSONSerialization.jsonObject(with: LinkProtocol.encode(.noodlet(conversationID: bot.conversationID, attachmentID: link))) as! [String: Any]
        request["waitsWhilePacking"] = nil
        let identity = try LinkIdentity.loadOrCreate(at: f.root.appendingPathComponent("Device/device.key"))
        let (answer, _) = try await LinkClient.exchange(try JSONSerialization.data(withJSONObject: request), identity: identity,
                                                        hubKey: f.link.key, endpoints: f.link.endpoints, timeout: .seconds(10))
        guard case .noodlet(let readied) = try LinkProtocol.decodeResponse(answer) else { return XCTFail("no noodlet") }
        XCTAssertEqual(readied.byteCount, f.applet.archive.count)
        XCTAssertEqual(f.applet.packingReads, 0)
        guard case .noodlet(let current) = try await f.device.request(.noodlet(conversationID: bot.conversationID, attachmentID: link))
        else { return XCTFail("no noodlet") }
        XCTAssertEqual(current.byteCount, f.applet.filesSize)
    }

    /// Watching live, too, Applet checks the noodlet is the bot's as it starts it.
    func testTheHubStartsALiveNoodletAsTheBotThatSharedIt() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        let (channel, _) = try await f.device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: link))
        channel.cancel()
        let asked = f.applet.asked.filter { [.info, .open].contains($0.0) }
        XCTAssertEqual(asked.map(\.0), [.info, .info, .open])
        XCTAssertEqual(asked.map(\.1), Array(repeating: bot.id.uuidString.lowercased(), count: 3))
    }

    /// Applet checks too that the noodlet is the bot's, as it reads it: the Hub asks for its files
    /// and data as the bot that shared it, never as the Mac's own person.
    func testTheHubAsksForANoodletAsTheBotThatSharedIt() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        guard case .noodlet(let readied) = try await f.device.request(.noodlet(conversationID: bot.conversationID, attachmentID: link))
        else { return XCTFail("no noodlet") }
        _ = try await f.device.request(.noodletArchive(grant: readied.grant, offset: 0))
        let call = try JSONEncoder().encode(NoodletStoreCall(operation: "read", path: "a.txt"))
        _ = try await f.device.request(.noodletCall(LinkNoodletCall(grant: readied.grant, id: UUID(), offset: 0, total: call.count, data: call)))
        let asked = f.applet.asked.filter { [.info, .archive, .artifact, .store].contains($0.0) }
        XCTAssertEqual(asked.map(\.0), [.info, .archive, .artifact, .store])
        XCTAssertEqual(asked.map(\.1), Array(repeating: bot.id.uuidString.lowercased(), count: 4))
    }

    /// What one person's device readied is theirs alone; another user's device holding its grant gets nothing.
    func testAGrantIsItsUsersAlone() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        guard case .noodlet(let readied) = try await f.device.request(.noodlet(conversationID: bot.conversationID, attachmentID: link))
        else { return XCTFail("no noodlet") }
        let bob = try f.hub.access.addUser(named: "Bob")
        let other = HubPairing(directory: FileManager.default.temporaryDirectory.appendingPathComponent("noodle-bob-\(UUID())"), deviceName: "Phone")
        await other.join(try f.link.invite(bob).url().absoluteString)
        for request: LinkRequest in [.noodletArchive(grant: readied.grant, offset: 0),
                                     .noodletCall(LinkNoodletCall(grant: readied.grant, id: UUID(), offset: 0, total: 2, data: Data("{}".utf8)))] {
            do {
                _ = try await other.request(request)
                XCTFail("another user used the grant")
            } catch { XCTAssertEqual(error.localizedDescription, "Open this noodlet again.") }
        }
        XCTAssertTrue(f.applet.calls.isEmpty)
    }

    /// The same rule as watching it live: only a noodlet from the bot's own folder runs on a device.
    func testAnotherBotsNoodletDoesNotRunOnTheDevice() async throws {
        let f = try await fixture()
        let kai = try f.hub.bots.create(LinkBotDraft(name: "Kai", provider: "claude-code"), for: f.ada)
        let eli = try f.hub.bots.create(LinkBotDraft(name: "Eli", provider: "claude-code"), for: f.ada)
        let borrowed = try post(made(in: folder(of: eli, f), f), in: kai, byBot: true, hub: f.hub)
        do {
            _ = try await f.device.request(.noodlet(conversationID: kai.conversationID, attachmentID: borrowed))
            XCTFail("another bot's noodlet was readied")
        } catch { XCTAssertEqual(error.localizedDescription, "That noodlet is not this bot's.") }
    }

    /// Whoever runs the Hub decides who may run noodlets on it, for everyone and for each plan. Refused, a noodlet still
    /// opens to run on the person's device, and the device is told so it need not offer the Hub.
    func testTheHubsOwnerDecidesWhoRunsNoodletsOnIt() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        let plan = try XCTUnwrap(f.hub.access.plans.first { $0.name == "Family" })
        func offered() async throws -> Bool {
            guard case .status(let status) = try await f.device.request(.status) else { throw LinkError("no status") }
            return status.streamsNoodlets
        }
        func assertRefused(_ why: String) async throws {
            let told = try await offered()
            XCTAssertFalse(told, why)
            let channel = try await f.device.channel(.openSurface(conversationID: bot.conversationID, attachmentID: link))
            defer { channel.cancel() }
            var refusal: String?
            do {
                for try await frame in channel.frames { if case .packets? = LinkSurface.message(frame) { break } }
            } catch { refusal = error.localizedDescription }
            XCTAssertEqual(refusal, "This Noodle Hub doesn’t run noodlets for you. Run it on your device instead.", why)
            XCTAssertEqual(f.applet.opened, [], why)
            guard case .noodlet = try await f.device.request(.noodlet(conversationID: bot.conversationID, attachmentID: link))
            else { return XCTFail("\(why): it did not open to run on the device") }
        }
        let first = try await offered()
        XCTAssertTrue(first, "Allowed until someone decides otherwise")
        f.hub.access.setStreamsNoodlets(false, in: plan)
        try await assertRefused("refused by the plan")
        f.hub.access.setStreamsNoodlets(true, in: plan)
        f.hub.access.setStreamsNoodlets(false)
        try await assertRefused("refused for the whole Hub, whatever the plan says")
        f.hub.access.setStreamsNoodlets(true)
        let (channel, _) = try await f.device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: link))
        channel.cancel()
        XCTAssertEqual(f.applet.opened.count, 1)
    }

    /// Turning it or noodlets off, for everyone or for their plan, also ends what someone is watching, and says why.
    func testTurningRunOnHubOffEndsTheNoodletSomeoneWatches() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let link = try post(made(in: folder(of: bot, f), f), in: bot, byBot: true, hub: f.hub)
        let plan = try XCTUnwrap(f.hub.access.plans.first { $0.name == "Family" })
        let noRun = "This Noodle Hub doesn’t run noodlets for you. Run it on your device instead."
        for (why, says, turn) in [("the plan", noRun, { f.hub.access.setStreamsNoodlets($0, in: plan) }),
                                  ("the whole Hub", noRun, { f.hub.access.setStreamsNoodlets($0) }),
                                  ("noodlets in the plan", "Your plan does not include noodlets.", { f.hub.access.setOffers(.noodlets, $0, in: plan) }),
                                  ("noodlets on the whole Hub", "This Noodle Hub doesn’t offer noodlets right now.", { f.hub.access.setOffers(.noodlets, $0) })]
            as [(String, String, (Bool) -> Void)] {
            let (channel, _) = try await f.device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: link))
            let timeout = Task { try await Task.sleep(for: .seconds(10)); channel.cancel() }
            defer { timeout.cancel(); channel.cancel() }
            turn(false)
            var reason: String?
            let began = Date()
            for try await frame in channel.frames { if case .failed(let why)? = LinkSurface.message(frame) { reason = why } }
            XCTAssertLessThan(Date().timeIntervalSince(began), 9, "It ends by itself, turned off for \(why)")
            XCTAssertEqual(reason, says, "Turned off for \(why)")
            turn(true)
        }
    }

    /// A noodlet that uses the camera, microphone or screen would get the Hub's if streamed, so
    /// the Hub never streams it, even to a device that cannot run it itself.
    func testANoodletThatSensesIsNeverStreamed() async throws {
        let f = try await fixture()
        let bot = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let noodlet = made(in: folder(of: bot, f), f)
        f.applet.permissions[noodlet] = ["microphone": "not-requested"]
        let link = try post(noodlet, in: bot, byBot: true, hub: f.hub)
        let channel = try await f.device.channel(.openSurface(conversationID: bot.conversationID, attachmentID: link))
        defer { channel.cancel() }
        var refusal: String?
        do {
            for try await frame in channel.frames { if case .packets? = LinkSurface.message(frame) { break } }
        } catch { refusal = error.localizedDescription }
        XCTAssertEqual(refusal, "This noodlet uses the camera, microphone or screen, so it runs on your device. Update Noodle to open it.")
        XCTAssertEqual(f.applet.opened, [])
        guard case .noodlet = try await f.device.request(.noodlet(conversationID: bot.conversationID, attachmentID: link))
        else { return XCTFail("it did not open to run on the device") }
    }

    func testNoodletsOfAnotherBotOrPostedByAPersonNeverOpen() async throws {
        let f = try await fixture()
        let alfred = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: f.ada)
        let jeeves = try f.hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "claude-code"), for: f.ada)
        let theirs = made(in: folder(of: jeeves, f), f), unknown = UUID(), own = made(in: folder(of: alfred, f), f)
        let lookalike = made(in: URL(fileURLWithPath: folder(of: alfred, f).path + "-copy"), f)
        let borrowed = try post(theirs, in: alfred, byBot: true, hub: f.hub)
        let pasted = try post(unknown, in: alfred, byBot: true, hub: f.hub)
        let beside = try post(lookalike, in: alfred, byBot: true, hub: f.hub)
        let typed = try post(own, in: alfred, byBot: false, hub: f.hub)
        let isOpened = await opens(borrowed, in: alfred, f)
        XCTAssertFalse(isOpened, "another bot's noodlet opened")
        let isPasted = await opens(pasted, in: alfred, f)
        XCTAssertFalse(isPasted, "a noodlet from no bot's folder opened")
        let isBeside = await opens(beside, in: alfred, f)
        XCTAssertFalse(isBeside, "a folder named like the bot's counted as its")
        let isTyped = await opens(typed, in: alfred, f)
        XCTAssertFalse(isTyped, "a link the person posted opened")
        XCTAssertEqual(f.applet.opened, [])
    }
}
