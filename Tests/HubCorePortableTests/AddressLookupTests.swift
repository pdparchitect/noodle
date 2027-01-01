// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubLink
import NoodleCore
import NoodleRuntime
import XCTest

@MainActor final class AddressLookupTests: XCTestCase {
    actor Push: LinkPushTransport {
        var records = [PushAddress]()
        var reads = 0
        func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
            switch url.path {
            case "/v1/address/publish":
                let record = try JSONDecoder().decode(PushAddress.self, from: body)
                guard record.isValid(at: Int64(Date().timeIntervalSince1970 * 1000)) else { return (400, Data()) }
                records.append(record)
                return (200, Data())
            case "/v1/address/lookup":
                reads += 1
                let slot = try JSONDecoder().decode(PushAddressLookup.self, from: body).slot
                guard let record = records.last(where: { $0.slot == slot }), !record.blob.isEmpty else { return (404, Data()) }
                return (200, try JSONEncoder().encode(record))
            default: return (404, Data())
            }
        }
    }

    func testDisabledByDefaultWithoutPushAndWithdrawsOnDisableAndUnpair() async throws {
        let direct = try TestHub(self)
        XCTAssertFalse(direct.link.addressLookup)
        try await direct.start()
        let first = try await direct.device("Phone", of: direct.access.addUser(named: "Ada"))
        XCTAssertNil(first.status?.addressLookup)
        let push = Push()
        let root = direct.root.appendingPathComponent("Other")
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let factory = NetworkPolicyTests.Factory()
        func service() -> HubLinkService {
            HubLinkService(hubName: "Fixture", directory: root, access: access,
                           profiles: HarnessProfilesController(store: HarnessProfileStore(root: root)),
                           listen: { _, port, _, _ in factory.make(port) }, network: nil,
                           localEndpoints: { _ in [] }, callPushes: push)
        }
        let link = service()
        defer { link.stop() }
        XCTAssertTrue(link.addressLookup)
        link.manualAddress = "books.example.com:40000"
        let device = access.addDevice(named: "Phone", key: LinkIdentity().publicKey, for: try access.addUser(named: "Ada"), at: Date())
        let reader = try access.addressPublisher(for: device).reader
        try await Task.sleep(for: .milliseconds(20))
        await link.start()
        try await wait(push, for: 1)
        link.manualAddress = "books.example.com:40100"
        try await wait(push, for: 2)
        let records = await push.records
        let changed = try reader.open(records[1], from: link.key, now: Date(), after: records[0].issued)
        XCTAssertEqual(changed, [.init(host: "books.example.com", port: 40100)])
        link.addressLookup = false
        try await wait(push, for: 3)
        XCTAssertFalse(service().addressLookup)
        link.addressLookup = true
        try await wait(push, for: 4)
        access.remove(device)
        try await wait(push, for: 5)
        let withdrawals = await push.records.map { $0.blob.isEmpty }
        XCTAssertEqual(withdrawals, [false, false, true, false, true])
    }

    private func wait(_ push: Push, for count: Int) async throws {
        for _ in 0..<100 {
            if await push.records.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw LinkError("The Hub did not publish the expected update.")
    }

    #if os(Linux)
    actor Router: RouterPortMapper {
        var host = "192.0.2.1"
        func change() { host = "192.0.2.2" }
        func map(port: UInt16) async throws -> RouterMapping {
            .init(endpoint: .init(host: host, port: port), method: .natPMP, lifetime: 3600)
        }
        func renew(_ mapping: RouterMapping) async throws -> RouterMapping { try await map(port: mapping.endpoint.port) }
        func unmap(_ mapping: RouterMapping) async {}
    }

    /// In a private network namespace, assign 192.0.2.1 and 192.0.2.2 to lo. Drop
    /// traffic to .1 once the marker appears, then remove the marker to resume the test.
    func testRouterRenumberedWhileAway() async throws {
        guard let marker = ProcessInfo.processInfo.environment["NOODLE_TEST_ROUTER_MARKER"] else {
            throw XCTSkip("Requires a private Linux network namespace with a simulated router")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let push = Push(), router = Router(), access = HubAccess(url: root.appendingPathComponent("access.json"))
        let link = HubLinkService(hubName: "Fixture", directory: root, access: access,
            profiles: HarnessProfilesController(store: HarnessProfileStore(root: root)), port: 0,
            listen: QUICListener.listen(certificates: root.appendingPathComponent("Certificates")), network: nil, router: router,
            routerChecks: .init(interval: .milliseconds(100), firstRetry: .seconds(1), longestRetry: .seconds(1), settle: .zero),
            localEndpoints: { _ in [] }, callPushes: push)
        await link.start()
        defer { link.stop() }
        let folder = root.appendingPathComponent("Phone")
        let joined = HubPairing(directory: folder, deviceName: "Phone", addressTransport: push)
        await joined.join(try link.invite(access.addUser(named: "Ada")).url().absoluteString)
        XCTAssertNil(joined.error)
        try await wait(push, for: 1)
        joined.reconnect()
        try Data().write(to: URL(fileURLWithPath: marker))
        for _ in 0..<200 where FileManager.default.fileExists(atPath: marker) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        let phone = HubPairing(directory: folder, deviceName: "Phone", addressTransport: push)
        XCTAssertEqual(phone.hub?.endpoints.map(\.host), ["192.0.2.1"])
        let started = ContinuousClock.now
        await router.change()
        try await wait(push, for: 2)
        let published = ContinuousClock.now
        await phone.refresh()
        let recovered = ContinuousClock.now
        print("Router change to publish", published - started, "publish to authenticated status", recovered - published)
        XCTAssertLessThan(recovered - started, .seconds(2))
        XCTAssertNil(phone.error)
        XCTAssertEqual(phone.endpoint?.host, "192.0.2.2")
        XCTAssertEqual(phone.hub?.endpoints.map(\.host), ["192.0.2.2"])
        let reads = await push.reads
        XCTAssertEqual(reads, 1)
    }
    #endif
}
