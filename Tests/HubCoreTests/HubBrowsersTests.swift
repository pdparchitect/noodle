// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import Foundation
import HubCore
import HubLink
import HubMac
import NoodleCore
import XCTest

/// Browsers made for a user on the Hub are theirs, and reach a bot only when assigned to it.
@MainActor final class HubBrowsersTests: XCTestCase {
    /// Noodle Browser on the Hub's Mac, as far as the Hub can tell.
    final class FakeBrowser: @unchecked Sendable {
        private let lock = NSLock()
        private var browsers: [RemoteBrowser] = []
        /// What this Noodle Browser says it can do; nil for one from before it said.
        var features: [String]?
        static let signInToken = UUID()
        private var fills: [(browser: UUID, values: BrowserSignInValues)] = []
        /// What people filled in, by browser.
        var filled: [(browser: UUID, values: BrowserSignInValues)] { lock.withLock { fills } }

        func call(_ request: BrowserRequest) throws -> BrowserResponse {
            try lock.withLock {
                var response = BrowserResponse()
                switch request.operation {
                case .create:
                    let draft = try XCTUnwrap(request.profile)
                    let made = RemoteBrowser(id: UUID(), name: draft.name, description: draft.description)
                    browsers.append(made)
                    response.browser = made
                case .update:
                    let index = try XCTUnwrap(browsers.firstIndex { $0.id == request.browserID })
                    browsers[index].name = request.profile?.name ?? browsers[index].name
                    // As Noodle Browser does: no description keeps the one it has, and an empty one clears it.
                    if let description = request.profile?.description { browsers[index].description = description.isEmpty ? nil : description }
                    response.browser = browsers[index]
                case .delete:
                    browsers.removeAll { $0.id == request.browserID }
                case .setOwner:
                    guard knowsOwners else { throw BrowserError("This needs a newer app. Update it.") }
                    // Deleted before the Hub's word arrived, as can happen.
                    guard let index = browsers.firstIndex(where: { $0.id == request.browserID }) else { throw BrowserError("No such browser.") }
                    browsers[index].owner = request.owner
                case .signInForm, .signInFill:
                    // One from before sign-in cannot read the request.
                    guard features?.contains(BrowserSignInForm.feature) == true else { throw BrowserError("This needs a newer app. Update it.") }
                    if let values = request.signIn { fills.append((try XCTUnwrap(request.browserID), values)); response.submitted = values.submit }
                    else {
                        response.signInForm = BrowserSignInForm(token: Self.signInToken, host: "login.example.test", pageHost: "shop.example.test",
                                                                secure: true, crossOrigin: true,
                                                                fields: [BrowserSignInField(kind: .username, label: "Email"), BrowserSignInField(kind: .password)])
                    }
                default:
                    break
                }
                response.browsers = browsers
                if request.operation == .idle { response.idle = pendingIdle; pendingIdle = [] }
                if request.operation == .list { response.features = features }
                return response
            }
        }

        /// Whom Noodle Browser was last told a browser is kept for.
        func owner(of id: UUID) -> BrowserOwner? { lock.withLock { browsers.first { $0.id == id }?.owner } }

        /// What Noodle Browser reports next as tabs bots left unused.
        var idle: [BrowserIdleNotice] {
            get { lock.withLock { pendingIdle } }
            set { lock.withLock { pendingIdle = newValue } }
        }
        private var pendingIdle: [BrowserIdleNotice] = []

        /// False for one from before owners, which cannot read the request.
        var knowsOwners = true

        /// As a Noodle Browser from before it kept owners.
        func forgetOwners() { lock.withLock { for index in browsers.indices { browsers[index].owner = nil } } }
    }

    private var browser = FakeBrowser()
    private let computer = HubComputersTests.FakeComputer()
    private let surfaces = FakeSurfaces(width: 800)

    private func hub() throws -> (Hub, HubUser, HubUser) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-browsers-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let browser = self.browser, computer = self.computer, surfaces = self.surfaces
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil,
                      computer: { try computer.call($0) }, browser: { try browser.call($0) },
                      surfaces: SurfaceOpeners(browser: { try surfaces.open("\($0.browserID!) \($0.tabID?.uuidString ?? "-")") }))
        try hub.repository.prepare()
        let family = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: family)
        let ada = try hub.access.addUser(named: "Ada"), bob = try hub.access.addUser(named: "Bob")
        hub.access.move(ada, to: family)
        hub.access.move(bob, to: family)
        return (hub, ada, bob)
    }

    func testABotIsToldOfTabsItLeftOpenAndUnused() async throws {
        let (hub, ada, _) = try hub()
        let alfred = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: ada)
        browser.idle = [BrowserIdleNotice(agentID: alfred.id, tabIDs: [UUID()], note: "Docs is unused"),
                        BrowserIdleNotice(agentID: UUID(), tabIDs: [UUID()], note: "Not a bot here")]
        await hub.bots.checkIdleBrowsers()
        var notes: [String] = []
        for _ in 0..<50 where notes.isEmpty {
            notes += try hub.repository.listWakes(agentID: alfred.id).due.map(\.note)
            if notes.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        }
        XCTAssertEqual(notes, ["Docs is unused"])
    }

    /// Noodle Browser lists the Hub's browsers under the people they are kept for.
    func testNoodleBrowserIsToldWhomEachBrowserIsFor() async throws {
        let (hub, ada, _) = try hub()
        let made = try await hub.browsers.create(BrowserDraft(name: "Work"), for: ada)
        func owner(_ expected: BrowserOwner?) async throws {
            for _ in 0..<50 where browser.owner(of: made.id) != expected { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(browser.owner(of: made.id), expected)
        }
        try await owner(BrowserOwner(id: ada.id, name: "Ada"))
        try hub.access.rename(ada, to: "Ada Lovelace")
        try await owner(BrowserOwner(id: ada.id, name: "Ada Lovelace"))
        // One that lost it, as when it was made before Noodle Browser kept owners, gets it back.
        browser.forgetOwners()
        await hub.browsers.refresh()
        try await owner(BrowserOwner(id: ada.id, name: "Ada Lovelace"))
        hub.remove(ada)
        try await owner(nil)
    }

    /// A Noodle Browser from before owners refuses the Hub's word; its browsers still work, under Hub alone.
    func testABrowserAppFromBeforeOwnersStillWorks() async throws {
        let (hub, ada, _) = try hub()
        browser.knowsOwners = false
        let made = try await hub.browsers.create(BrowserDraft(name: "Work"), for: ada)
        await hub.browsers.refresh()
        XCTAssertEqual(hub.browsers.browsers(for: ada).map(\.id), [made.id])
        XCTAssertNil(browser.owner(of: made.id))
        // Once updated, the next refresh names the owner.
        browser.knowsOwners = true
        await hub.browsers.refresh()
        XCTAssertEqual(browser.owner(of: made.id), BrowserOwner(id: ada.id, name: "Ada"))
    }

    func testABrowserMadeForAUserReachesOnlyTheBotsItIsAssignedTo() async throws {
        let (hub, ada, bob) = try hub()
        let alfred = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: ada)
        try hub.bots.startTools()
        addTeardownBlock { await MainActor.run { hub.bots.stop() } }

        let made = try await hub.browsers.create(BrowserDraft(name: "Work"), for: ada)
        XCTAssertEqual(hub.browsers.browsers(for: ada).map(\.id), [made.id])
        XCTAssertEqual(hub.browsers.browsers(for: bob), [])

        let agent = try XCTUnwrap(try hub.repository.loadAgents().first { $0.id == alfred.id })
        let skill = hub.repository.directory(for: agent).appendingPathComponent(".agents/skills/browser/SKILL.md")
        XCTAssertFalse(FileManager.default.fileExists(atPath: skill.path), "Making a browser gave it to a bot")
        try hub.browsers.assign([made.id], to: alfred.id, for: ada)
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: skill.path) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: skill.path))

        let renamed = try await hub.browsers.update(made.id, with: BrowserDraft(name: "Office"), for: ada)
        XCTAssertEqual(renamed.name, "Office")
    }

    /// A bot given one of its person's browsers is woken to hear it, and again when the browser is deleted.
    func testABotIsWokenWhenItIsGivenABrowserOrLosesIt() async throws {
        let (hub, ada, _) = try hub()
        let alfred = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: ada)
        let made = try await hub.browsers.create(BrowserDraft(name: "Work"), for: ada)

        try hub.browsers.assign([made.id], to: alfred.id, for: ada)
        var notes: [String] = []
        for _ in 0..<50 where notes.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            notes = try hub.repository.listWakes(agentID: alfred.id).due.map(\.note)
        }
        XCTAssertTrue(notes.first?.contains("You were given the browser Work.") == true, "\(notes)")

        try await hub.browsers.delete(made.id, for: ada)
        notes = []
        for _ in 0..<50 where notes.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            notes = try hub.repository.listWakes(agentID: alfred.id).due.map(\.note)
        }
        XCTAssertTrue(notes.first?.contains("You no longer have the browser Work") == true, "\(notes)")
    }

    func testOnlyItsOwnerUsesOrDeletesABrowser() async throws {
        let (hub, ada, bob) = try hub()
        let made = try await hub.browsers.create(BrowserDraft(name: "Work"), for: ada)
        let alfred = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: ada)
        let jeeves = try hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "claude-code"), for: bob)
        XCTAssertThrowsError(try hub.browsers.assign([made.id], to: jeeves.id, for: bob))
        try hub.browsers.assign([made.id], to: alfred.id, for: ada)
        do {
            try await hub.browsers.delete(made.id, for: bob)
            XCTFail("Bob deleted Ada's browser")
        } catch {}
        try await hub.browsers.delete(made.id, for: ada)
        XCTAssertEqual(hub.browsers.browsers(for: ada), [])
        XCTAssertEqual(hub.browsers.assigned(to: alfred.id, for: ada), [])
    }

    /// Its owner renames and describes a browser; no description keeps the one it has, and an empty one clears it.
    func testOnlyItsOwnerRenamesOrDescribesABrowser() async throws {
        let (hub, ada, bob) = try hub()
        let made = try await hub.browsers.create(BrowserDraft(name: "Work", description: "Office sign-ins"), for: ada)
        do {
            _ = try await hub.browsers.update(made.id, with: BrowserDraft(name: "Mine", description: ""), for: bob)
            XCTFail("Bob changed Ada's browser")
        } catch {
            XCTAssertEqual(error.localizedDescription, "That browser is not yours or no longer exists.")
        }
        XCTAssertEqual(hub.browsers.link(for: ada).map(\.name), ["Work"])
        XCTAssertEqual(hub.browsers.link(for: ada).first?.description, "Office sign-ins")

        let renamed = try await hub.browsers.update(made.id, with: BrowserDraft(name: "Office"), for: ada)
        XCTAssertEqual(hub.browsers.link(renamed, for: ada).description, "Office sign-ins")
        _ = try await hub.browsers.update(made.id, with: BrowserDraft(name: "Office", description: ""), for: ada)
        XCTAssertEqual(hub.browsers.link(for: ada).map(\.name), ["Office"])
        XCTAssertNil(hub.browsers.link(for: ada).first?.description)
    }

    func testAPlanLimitsHowManyBrowsersEachUserKeeps() async throws {
        let (hub, ada, bob) = try hub()
        let family = try XCTUnwrap(hub.access.plans.first { $0.name == "Family" })
        hub.access.setBrowserLimit(1, in: family)
        let work = try await hub.browsers.create(BrowserDraft(name: "Work"), for: ada)
        do {
            _ = try await hub.browsers.create(BrowserDraft(name: "Home"), for: ada)
            XCTFail("Ada made more browsers than the plan allows")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Your plan allows up to 1 browser. Delete it to make another.")
        }
        _ = try await hub.browsers.create(BrowserDraft(name: "Bob's"), for: bob)

        try await hub.browsers.delete(work.id, for: ada)
        _ = try await hub.browsers.create(BrowserDraft(name: "Home"), for: ada)
        XCTAssertEqual(hub.browsers.browsers(for: ada).map(\.name), ["Home"])
    }

    /// Browsers asked for at once count those still being made.
    func testBrowsersMadeAtOnceKeepToThePlan() async throws {
        let (hub, ada, _) = try hub()
        let family = try XCTUnwrap(hub.access.plans.first { $0.name == "Family" })
        hub.access.setBrowserLimit(1, in: family)
        let browsers = hub.browsers
        async let one = try? browsers.create(BrowserDraft(name: "Work"), for: ada)
        async let two = try? browsers.create(BrowserDraft(name: "Home"), for: ada)
        let made = await [one, two].compactMap { $0 }
        XCTAssertEqual(made.count, 1)
        XCTAssertEqual(hub.browsers.browsers(for: ada).count, 1)
    }

    func testADeviceKeepsBrowsersOnTheHub() async throws {
        let (hub, ada, _) = try hub()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-browser-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, bots: hub.bots,
                                  connections: hub.connections, computers: hub.computers, browsers: hub.browsers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(try link.invite(ada).url().absoluteString)

        guard case .browser(let made) = try await device.request(.createBrowser(LinkBrowserDraft(name: "Work"))) else { return XCTFail("not made") }
        guard case .bot(let bot) = try await device.request(.createBot(LinkBotDraft(name: "Alfred", provider: "claude-code"))) else {
            return XCTFail("no bot")
        }
        _ = try await device.request(.assignBrowsers(botID: bot.id, browserIDs: [made.id]))
        guard case .browser(let renamed) = try await device.request(.updateBrowser(id: made.id, LinkBrowserDraft(name: "Office", description: "Sign-ins"))) else {
            return XCTFail("not renamed")
        }
        XCTAssertEqual(renamed.name, "Office")
        XCTAssertEqual(renamed.description, "Sign-ins")
        guard case .browser(let cleared) = try await device.request(.updateBrowser(id: made.id, LinkBrowserDraft(name: "Office", description: ""))) else {
            return XCTFail("not changed")
        }
        XCTAssertNil(cleared.description)
        guard case .browsers(let listed) = try await device.request(.browsers) else { return XCTFail("not listed") }
        XCTAssertEqual(listed.map(\.id), [made.id])
        XCTAssertEqual(listed.first?.botIDs, [bot.id])
        XCTAssertEqual(listed.first?.name, "Office")
        XCTAssertNil(listed.first?.description)
        _ = try await device.request(.deleteBrowser(id: made.id))
        guard case .browsers(let left) = try await device.request(.browsers) else { return XCTFail("not listed") }
        XCTAssertEqual(left, [])
    }

    /// Devices keep the lists they were last sent, so they hear when the Hub or a plan leaves computers or browsers out or
    /// brings them back; otherwise one that asked meanwhile would keep an empty list, and save a bot without what it has.
    func testDevicesHearWhenTheHubOrTheirPlanLeavesComputersOrBrowsersOutAndBringsThemBack() async throws {
        let (hub, ada, bob) = try hub()
        let family = try XCTUnwrap(hub.access.plans.first { $0.name == "Family" })
        hub.access.move(bob, to: hub.access.plans[0])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-offers-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, bots: hub.bots,
                                  connections: hub.connections, computers: hub.computers, browsers: hub.browsers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let adas = HubPairing(directory: root.appendingPathComponent("Ada"), deviceName: "Ada’s Mac")
        await adas.join(try link.invite(ada).url().absoluteString)
        let bobs = HubPairing(directory: root.appendingPathComponent("Bob"), deviceName: "Bob’s Mac")
        await bobs.join(try link.invite(bob).url().absoluteString)
        let computer = try await hub.computers.create(LinkComputerDraft(template: "ubuntu", name: "Workbench"), for: ada)
        let browser = try await hub.browsers.create(LinkBrowserDraft(name: "Work"), for: ada)

        var adaHears = try await adas.subscribe().makeAsyncIterator(), bobHears = try await bobs.subscribe().makeAsyncIterator()
        var level = LinkNotifications.all
        /// What each heard of a change. Their choice for groups, which only they hear of, marks the end, so a missing word
        /// fails here rather than waits for ever.
        func heard(_ change: () -> Void) async throws -> (ada: [LinkEvent], bob: [LinkEvent]) {
            _ = try await (adas.request(.computers), bobs.request(.computers))
            change()
            _ = try await (adas.request(.computers), bobs.request(.computers))
            level = level == .all ? .mentions : .all
            try hub.bots.setGroupNotifications(level, for: ada)
            try hub.bots.setGroupNotifications(level, for: bob)
            let end = LinkEvent.groupNotificationsChanged(notifications: level)
            var ada: [LinkEvent] = [], bob: [LinkEvent] = []
            while let event = try await adaHears.next(), event != end { ada.append(event) }
            while let event = try await bobHears.next(), event != end { bob.append(event) }
            return (ada, bob)
        }
        func listed() async throws -> [UUID] {
            guard case .computers(let computers) = try await adas.request(.computers),
                  case .browsers(let browsers) = try await adas.request(.browsers) else { throw LinkError("Not listed") }
            return computers.map(\.id) + browsers.map(\.id)
        }
        let start = try await listed()
        XCTAssertEqual(start, [computer.id, browser.id])

        for (offer, event, left) in [(HubOffer.computers, LinkEvent.computersChanged, browser.id), (.browsers, .browsersChanged, computer.id)] {
            for offered in [false, true] {
                let everyone = try await heard { hub.access.setOffers(offer, offered) }
                XCTAssertEqual(everyone.ada, [event], "The Hub: \(offer) \(offered)")
                XCTAssertEqual(everyone.bob, [event], "The Hub: \(offer) \(offered)")
                let now = try await listed()
                XCTAssertEqual(now, offered ? [computer.id, browser.id] : [left])
            }
            for offered in [false, true] {
                let planned = try await heard { hub.access.setOffers(offer, offered, in: family) }
                XCTAssertEqual(planned.ada, [event], "Her plan: \(offer) \(offered)")
                XCTAssertEqual(planned.bob, [], "Not his plan: \(offer) \(offered)")
            }
        }
    }

    /// Another card in the same conversation, for another tab of the same browser.
    private var otherCard: ConversationAttachment?

    /// A tab one of Ada's bots shared in its conversation, and a device of hers to open it from.
    private func sharedTab() async throws -> (HubPairing, LinkBot, ConversationAttachment, RemoteBrowser, UUID) {
        let (hub, ada, _) = try hub()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-surface-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, bots: hub.bots,
                                  connections: hub.connections, computers: hub.computers, browsers: hub.browsers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(try link.invite(ada).url().absoluteString)

        let made = try await hub.browsers.create(BrowserDraft(name: "Work"), for: ada)
        let bot = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: ada)
        let tab = UUID()
        let card = try hub.repository.importLinkAttachment(BrowserLink.url(browser: made.id, tab: tab), into: bot.conversationID,
                                                           card: LinkCard(title: "Example", detail: "https://example.com"))
        _ = try hub.repository.sendAgentMessage(agentID: bot.id, conversationID: bot.conversationID, body: "Example", attachmentIDs: [card.id])
        // Another tab of the same browser, shared in the same conversation.
        let other = try hub.repository.importLinkAttachment(BrowserLink.url(browser: made.id, tab: UUID()), into: bot.conversationID,
                                                            card: LinkCard(title: "Other", detail: "https://example.org"))
        _ = try hub.repository.sendAgentMessage(agentID: bot.id, conversationID: bot.conversationID, body: "Other", attachmentIDs: [other.id])
        otherCard = other

        return (device, bot, card, made, tab)
    }

    /// An older Noodle Browser cannot show tabs live and cannot say so; the Hub names the app to update.
    func testALiveViewAnOldBrowserCannotShowNamesTheAppToUpdate() async throws {
        let (device, bot, card, _, _) = try await sharedTab()
        surfaces.refusal = "The data couldn\u{2019}t be read because it isn\u{2019}t in the correct format."
        func reason() async throws -> String? {
            let channel = try await device.channel(.openSurface(conversationID: bot.conversationID, attachmentID: card.id))
            defer { channel.cancel() }
            for try await frame in channel.frames { if case .failed(let why)? = LinkSurface.message(frame) { return why } }
            return nil
        }
        let old = try await reason()
        XCTAssertEqual(old, "Update \(BrowserBuildIdentity.current.appName) to watch it live.")
        browser.features = [SurfaceSocket.feature]
        surfaces.refusal = "Tab not found in this browser."
        let current = try await reason()
        XCTAssertEqual(current, "Tab not found in this browser.", "a browser that can show tabs live lost its own reason")
    }

    /// Clicking a browser card in a Hub bot's conversation shows its tab live and takes the person's input.
    func testAPersonWatchesAndUsesTheTabACardPointsAt() async throws {
        let (device, bot, card, made, tab) = try await sharedTab()
        let (channel, packets) = try await device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: card.id))
        defer { channel.cancel() }
        XCTAssertEqual(packets.first?.width, 800)
        channel.send(LinkSurface.control(.input(.text("hi"))))
        await waitUntil { !surfaces.inputs.isEmpty }
        XCTAssertEqual(surfaces.inputs.map(\.view), ["\(made.id) \(tab)"])
        XCTAssertEqual(surfaces.inputs.map(\.input), [.text("hi")])
    }

    /// Someone watching a tab live signs in with their device's own fields: the Hub finds the page's
    /// form and hands what they typed to the browser they watch, and only while they watch it.
    func testAPersonWatchingABrowserSignsInToIt() async throws {
        browser.features = [SurfaceSocket.feature, BrowserSignInForm.feature]
        let (device, bot, card, made, _) = try await sharedTab()
        guard case .status(let status) = try await device.request(.status) else { return XCTFail("no status") }
        XCTAssertTrue(status.signsInToBrowsers)
        let ask = LinkRequest.signInForm(conversationID: bot.conversationID, attachmentID: card.id)
        let fill = LinkSignInFill(source: .card(conversationID: bot.conversationID, attachmentID: card.id), token: FakeBrowser.signInToken,
                                  username: "ada@example.com", password: "correct horse")
        for request in [ask, .fillSignIn(fill)] {
            do { _ = try await device.request(request); XCTFail("signed in with nobody watching") }
            catch { XCTAssertEqual(error.localizedDescription, "Open the browser live to sign in.") }
        }
        XCTAssertTrue(browser.filled.isEmpty)

        let (channel, _) = try await device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: card.id))
        defer { channel.cancel() }
        guard case .signInForm(let form) = try await device.request(ask) else { return XCTFail("no form") }
        XCTAssertEqual(form, LinkSignInForm(token: FakeBrowser.signInToken, host: "login.example.test", pageHost: "shop.example.test",
                                            secure: true, crossOrigin: true,
                                            fields: [LinkSignInField(kind: .username, label: "Email"), LinkSignInField(kind: .password)]))
        guard case .done = try await device.request(.fillSignIn(fill)) else { return XCTFail("not filled") }
        XCTAssertEqual(browser.filled.map(\.browser), [made.id])
        XCTAssertEqual(browser.filled.map(\.values), [BrowserSignInValues(token: FakeBrowser.signInToken, username: "ada@example.com",
                                                                          password: "correct horse")])
    }

    /// A browser from someone's own list opens with no card, on the tab it was left on, and is signed in to as one
    /// opened from a card is. Another person's stays closed.
    func testAPersonOpensTheirBrowserWithNoCard() async throws {
        browser.features = [SurfaceSocket.feature, BrowserSignInForm.feature]
        let (device, bot, card, made, _) = try await sharedTab()
        let source = LinkSource.own(.browser(made.id))
        let (fromCard, _) = try await device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: card.id))
        defer { fromCard.cancel() }
        do { _ = try await device.signInForm(source); XCTFail("signed in to a view not open") }
        catch { XCTAssertEqual(error.localizedDescription, "Open the browser live to sign in.") }

        let (channel, _) = try await device.firstSurfacePackets(source.surface)
        defer { channel.cancel() }
        channel.send(LinkSurface.control(.input(.text("hi"))))
        await waitUntil { !surfaces.inputs.isEmpty }
        XCTAssertEqual(surfaces.inputs.map(\.view), ["\(made.id) -"])
        let form = try await device.signInForm(source)
        var entry = LinkSignInEntry()
        entry.username = "ada@example.com"
        try await device.fillSignIn(entry, form: form, for: source)
        XCTAssertEqual(browser.filled.map(\.browser), [made.id])
        let refused = try? await device.firstSurfacePackets(.openOwn(.browser(UUID())))
        XCTAssertNil(refused)
    }

    /// Watching another card in the same conversation does not let a device sign in to this one.
    func testSigningInNeedsThisCardWatched() async throws {
        browser.features = [SurfaceSocket.feature, BrowserSignInForm.feature]
        let (device, bot, card, _, _) = try await sharedTab()
        let other = try XCTUnwrap(otherCard)
        let (channel, _) = try await device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: other.id))
        defer { channel.cancel() }
        do {
            _ = try await device.request(.signInForm(conversationID: bot.conversationID, attachmentID: card.id))
            XCTFail("signed in to a card nobody watches")
        } catch { XCTAssertEqual(error.localizedDescription, "Open the browser live to sign in.") }
        guard case .signInForm = try await device.request(.signInForm(conversationID: bot.conversationID, attachmentID: other.id)) else {
            return XCTFail("the card watched offered no form")
        }
    }

    /// A Noodle Browser from before sign-in cannot say why it does nothing; the Hub names the app to update.
    func testSigningInWithAnOldBrowserNamesTheAppToUpdate() async throws {
        browser.features = [SurfaceSocket.feature]
        let (device, bot, card, _, _) = try await sharedTab()
        let (channel, _) = try await device.firstSurfacePackets(.openSurface(conversationID: bot.conversationID, attachmentID: card.id))
        defer { channel.cancel() }
        do {
            _ = try await device.request(.signInForm(conversationID: bot.conversationID, attachmentID: card.id))
            XCTFail("an old browser offered sign-in fields")
        } catch { XCTAssertEqual(error.localizedDescription, HubBrowsers.updateToSignIn) }
    }
}

/// Live views as a companion serves them: a picture pushed down each as it opens, and what the
/// viewer does recorded as it comes back up, with which view it was for.
final class FakeSurfaces: @unchecked Sendable {
    private let lock = NSLock()
    private let width: Double
    private var received: [(view: String, input: SurfaceInput)] = []

    init(width: Double) { self.width = width }

    var inputs: [(view: String, input: SurfaceInput)] { lock.withLock { received } }
    /// Why the companion refuses to show anything, when it does.
    var refusal: String? {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }
    private var refusing: String?

    func open(_ view: String) throws -> SurfaceSocket {
        if let refusal { throw LinkError(refusal) }
        var fds: [Int32] = [0, 0]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let companion = SurfaceSocket(fd: fds[0])
        companion.send(SurfacePacket.encode([SurfacePacket(sequence: 1, keyFrame: true, width: width, height: 480,
                                                           parameterSets: [Data([1]), Data([2])], sample: Data([3]))]))
        Task {
            for await frame in companion.frames {
                if case .input(let input)? = SurfaceControl(frame) { lock.withLock { received.append((view, input)) } }
            }
        }
        return SurfaceSocket(fd: fds[1])
    }
}

extension HubPairing {
    /// Opens a surface channel, checks it announces itself, and waits for its first video.
    func firstSurfacePackets(_ request: LinkRequest) async throws -> (LinkChannel, [SurfacePacket]) {
        let channel = try await channel(request)
        var opened = false
        for try await frame in channel.frames {
            switch LinkSurface.message(frame) {
            case .opened?: opened = true
            case .packets(let packets)?:
                XCTAssertTrue(opened, "video came before the channel said it was open")
                return (channel, packets)
            case .failed(let reason)?:
                throw LinkError(reason)
            case .controls?, .notice?, .paste?: break
            case nil: XCTFail("an unreadable surface frame")
            }
        }
        throw LinkError("The surface ended before any video.")
    }
}

/// Waits a little for something the Hub does in the background.
@MainActor func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
}
