// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
import HubCore
import HubLink
import HubMac
import NoodleCore
import NoodleHubClient
import XCTest

/// A paired device making and assigning computers on the Hub, over real QUIC on this Mac.
@MainActor final class HubComputerLinkTests: XCTestCase {
    private struct Fixture {
        let hub: Hub
        let ada: HubUser
        let device: HubPairing
        let computer: HubComputersTests.FakeComputer
    }

    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-computer-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let computer = HubComputersTests.FakeComputer()
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil, computer: { try computer.call($0) })
        try hub.repository.prepare()
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, bots: hub.bots,
                                  connections: hub.connections, computers: hub.computers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let family = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: family)
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: family)
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(try link.invite(ada).url().absoluteString)
        XCTAssertNil(device.error)
        return Fixture(hub: hub, ada: ada, device: device, computer: computer)
    }

    func testADeviceMakesAndAssignsComputersOnTheHub() async throws {
        let f = try await fixture()
        guard case .computerTemplates(let templates) = try await f.device.request(.computerTemplates) else { return XCTFail("no templates") }
        XCTAssertEqual(templates.map(\.id), ["ubuntu"])

        let events = try await f.device.subscribe()
        let requestID = UUID()
        _ = try await f.device.request(.createComputer(requestID: requestID, LinkComputerDraft(template: "ubuntu", name: "Workbench")))
        var made: LinkComputer?
        for try await event in events {
            if case .computerCreated(let id, let computer, let error) = event, id == requestID {
                XCTAssertNil(error)
                made = computer
                break
            }
        }
        let computer = try XCTUnwrap(made)
        XCTAssertEqual(computer.name, "Workbench")

        guard case .bot(let bot) = try await f.device.request(.createBot(LinkBotDraft(name: "Alfred", provider: "claude-code"))) else {
            return XCTFail("no bot")
        }
        _ = try await f.device.request(.assignComputers(botID: bot.id, computerIDs: [computer.id]))
        guard case .computer(let renamed) = try await f.device.request(.updateComputer(id: computer.id, LinkComputerDraft(name: "Bench", description: "For builds"))) else {
            return XCTFail("not renamed")
        }
        XCTAssertEqual(renamed.name, "Bench")
        XCTAssertEqual(renamed.description, "For builds")
        guard case .computer(let cleared) = try await f.device.request(.updateComputer(id: computer.id, LinkComputerDraft(name: "Bench", description: ""))) else {
            return XCTFail("not changed")
        }
        XCTAssertNil(cleared.description)
        guard case .computers(let listed) = try await f.device.request(.computers) else { return XCTFail("not listed") }
        XCTAssertEqual(listed.map(\.id), [computer.id])
        XCTAssertEqual(listed.first?.botIDs, [bot.id])
        XCTAssertEqual(listed.first?.name, "Bench")
        XCTAssertNil(listed.first?.description)

        _ = try await f.device.request(.deleteComputer(id: computer.id))
        guard case .computers(let left) = try await f.device.request(.computers) else { return XCTFail("not listed") }
        XCTAssertEqual(left, [])
    }

    /// The Mac's list of what a chat shared leaves out a computer once it is deleted, and only then.
    func testAMacStopsOfferingADeletedComputer() async throws {
        let f = try await fixture()
        let kept = try await f.hub.computers.create(LinkComputerDraft(template: "ubuntu", name: "Kept"), for: f.ada)
        let deleted = try await f.hub.computers.create(LinkComputerDraft(template: "ubuntu", name: "Deleted"), for: f.ada)
        let directory = f.device.directory.deletingLastPathComponent()
        let local = WorkspaceRepository(rootURL: directory.appendingPathComponent("Noodle"))
        try local.prepare()
        let mirror = HubMirror(pairing: f.device, repository: local, directory: directory.appendingPathComponent("Mirror"))
        func offered() -> [Bool] { [kept, deleted].map { mirror.offers(.computer($0.id, terminal: nil, view: "web")) } }
        XCTAssertEqual(offered(), [true, true], "Before the Hub listed any")
        try await mirror.refreshComputers()
        XCTAssertEqual(offered(), [true, true])
        try await mirror.deleteComputer(deleted.id)
        XCTAssertEqual(offered(), [true, false])

        // Nor any computer or noodlet while the Hub leaves them out.
        func noodlet() -> Bool { mirror.offers(.noodlet(UUID())) }
        XCTAssertTrue(noodlet())
        f.hub.access.setOffers(.computers, false)
        f.hub.access.setOffers(.noodlets, false)
        await f.device.refresh(quietly: true)
        XCTAssertEqual(offered(), [false, false])
        XCTAssertFalse(noodlet())
        f.hub.access.setOffers(.computers, true)
        f.hub.access.setOffers(.noodlets, true)
        await f.device.refresh(quietly: true)
        XCTAssertEqual(offered(), [true, false])
        XCTAssertTrue(noodlet())
    }

    /// A device, however old, is offered only the kinds of computer the user's plan includes, and is refused the others.
    func testADeviceIsOfferedOnlyTheKindsOfComputerThePlanIncludes() async throws {
        let f = try await fixture()
        f.computer.templates = [ComputerTemplateSummary(id: "desktop", name: "Desktop", description: "", symbol: "desktopcomputer"),
                                ComputerTemplateSummary(id: "shell", name: "Shell", description: "", symbol: "terminal")]
        let family = try XCTUnwrap(f.hub.access.plans.first { $0.name == "Family" })
        f.hub.access.setComputerTypes(["shell"], in: family)
        guard case .computerTemplates(let templates) = try await f.device.request(.computerTemplates) else { return XCTFail("no templates") }
        XCTAssertEqual(templates.map(\.id), ["shell"])

        let events = try await f.device.subscribe()
        let requestID = UUID()
        _ = try await f.device.request(.createComputer(requestID: requestID, LinkComputerDraft(template: "desktop", name: "Desk")))
        for try await event in events {
            if case .computerCreated(let id, let computer, let error) = event, id == requestID {
                XCTAssertNil(computer)
                XCTAssertEqual(error, "Your plan does not include this kind of computer.")
                break
            }
        }
        XCTAssertEqual(f.hub.computers.computers(for: f.ada), [])
    }
}
