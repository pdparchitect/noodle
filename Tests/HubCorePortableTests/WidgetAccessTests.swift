// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import NoodleCore
import XCTest

@MainActor final class WidgetAccessTests: XCTestCase {
    private actor Push: CallPushTransport {
        var requests = [PushRingRequest]()
        let rejects: Bool
        init(rejects: Bool = false) { self.rejects = rejects }
        func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
            requests.append(try JSONDecoder().decode(PushRingRequest.self, from: body))
            if rejects {
                return (401, try JSONEncoder().encode(PushRingResult(outcome: .rejected, reason: "badGrant")))
            }
            return (200, Data())
        }
    }

    func testReaderUsesOnlyItsFolderAndLosesAccessWithPhone() async throws {
        let hub = try TestHub(self)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Ada")
        let other = try hub.access.addUser(named: "Other")
        let phone = try await hub.device("Phone", of: owner)
        XCTAssertEqual(phone.status?.supportsWidgets, true)
        let own = try hub.repository.createAgent(named: "Mine").agent
        hub.access.setOwner(owner, ofBot: own.id)
        hub.access.setOwner(other, ofBot: try hub.repository.createAgent(named: "Theirs").agent.id)
        let folder = hub.root.appendingPathComponent("Widget")
        XCTAssertEqual(phone.status?.supportsWidgetPush, false)
        let grant = try phone.callGrant(sealed: Data([1]), expiresAt: Date().addingTimeInterval(300), widgets: true)
        try await phone.setWidgetAccess(enabled: true, grant: grant, directory: folder)
        XCTAssertNil(hub.access.devices.first?.widgetGrant)
        hub.bots.onChange?(owner.id, .botsChanged)
        let connection = try XCTUnwrap(phone.hub)
        let device = try XCTUnwrap(hub.access.devices.first)
        // Make the entire app pairing unavailable to the extension.
        try FileManager.default.moveItem(at: phone.directory, to: hub.root.appendingPathComponent("Hidden"))
        let rows = try await HubPairing.widgetBots(in: folder)
        XCTAssertEqual(rows.map(\.name), ["Mine"])
        let reader = try LinkIdentity.loadOrCreate(at: folder.appendingPathComponent("widget.key"))
        XCTAssertNotEqual(reader.publicKey, device.key)
        for denied in [LinkRequest.bots, .subscribe, .leave, .deleteBot(id: own.id)] {
            let (data, _) = try await LinkClient.exchange(try LinkProtocol.encode(denied), identity: reader,
                                                         hubKey: connection.key, endpoints: connection.endpoints)
            guard case .failure = try LinkProtocol.decodeResponse(data) else { return XCTFail("Unexpected access") }
        }
        try hub.repository.setAgentArchived(true, agentID: own.id)
        let updated = try await HubPairing.widgetBots(in: folder)
        XCTAssertTrue(updated.isEmpty)
        hub.access.remove(device)
        do {
            _ = try await HubPairing.widgetBots(in: folder)
            XCTFail("Removed phone retained access")
        } catch {}
    }

    func testOlderPushRefusalDropsOnlyWidgetGrantAndReaderStillWorks() async throws {
        let push = Push(rejects: true)
        let hub = try TestHub(self, push: push)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Ada")
        let phone = try await hub.device("Phone", of: owner)
        XCTAssertEqual(phone.status?.supportsWidgetPush, true)
        let folder = hub.root.appendingPathComponent("Widget")
        let expires = Date().addingTimeInterval(300)
        let call = try phone.callGrant(sealed: Data([1]), expiresAt: expires)
        _ = try await phone.request(.callPush(.init(grant: call, callKey: Data(repeating: 0, count: 32))))
        let widget = try phone.callGrant(sealed: Data([2]), expiresAt: expires, widgets: true)
        try await phone.setWidgetAccess(enabled: true, grant: widget, directory: folder)
        hub.bots.onChange?(owner.id, .botsChanged)
        try await Task.sleep(for: .milliseconds(2300))
        let requests = await push.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertNil(hub.access.devices.first?.widgetGrant)
        XCTAssertEqual(hub.access.devices.first?.callPush?.grant, call)
        let rows = try await HubPairing.widgetBots(in: folder)
        XCTAssertTrue(rows.isEmpty)
    }

    func testRequestChangesPreemptOrdinaryUpdatesAndCoalesce() async throws {
        let push = Push()
        let hub = try TestHub(self, push: push)
        try await hub.start()
        let owner = try hub.access.addUser(named: "Ada")
        let phone = try await hub.device("Phone", of: owner)
        let folder = hub.root.appendingPathComponent("Widget")
        let grant = try phone.callGrant(sealed: Data([1]), expiresAt: Date().addingTimeInterval(300), widgets: true)
        try await phone.setWidgetAccess(enabled: true, grant: grant, directory: folder)
        hub.bots.onChange?(owner.id, .botPhase(botID: UUID(), phase: .working))
        for _ in 0..<5 { hub.bots.onChange?(owner.id, .botsChanged) }
        try await Task.sleep(for: .milliseconds(2300))
        let requests = await push.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.grant, grant)
        XCTAssertTrue(request.hasValidSignature && request.blob.isEmpty)
        try await phone.setWidgetAccess(enabled: false, grant: nil, directory: folder)
        XCTAssertNil(hub.access.devices.first?.widgetKey)
        XCTAssertNil(hub.access.devices.first?.widgetGrant)
    }
}
