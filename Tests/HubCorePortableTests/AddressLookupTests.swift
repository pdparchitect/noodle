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
        var attempts = [PushAddress]()
        var failures = 0
        var attemptedAt = [ContinuousClock.Instant]()
        func failNext(_ count: Int) { failures = count }
        func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
            switch url.path {
            case "/v1/address/publish":
                let record = try JSONDecoder().decode(PushAddress.self, from: body)
                guard record.isValid(at: Int64(Date().timeIntervalSince1970 * 1000)) else { return (400, Data()) }
                attempts.append(record)
                attemptedAt.append(.now)
                if failures > 0 {
                    failures -= 1
                    if failures == 1 { throw URLError(.notConnectedToInternet) }
                    return (429, Data())
                }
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
        for _ in 0..<300 {
            if await push.records.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw LinkError("The Hub did not publish the expected update.")
    }

    func testNewerAddressReplacesFailedPublicationAndChecksRouterImmediately() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let push = Push(), router = Router(), access = HubAccess(url: root.appendingPathComponent("access.json"))
        let factory = NetworkPolicyTests.Factory()
        let link = HubLinkService(hubName: "Fixture", directory: root, access: access,
            profiles: HarnessProfilesController(store: HarnessProfileStore(root: root)),
            listen: { _, port, _, _ in factory.make(port) }, network: nil, router: router,
            localEndpoints: { _ in [] }, callPushes: push)
        defer { link.stop() }
        let device = access.addDevice(named: "Phone", key: LinkIdentity().publicKey,
                                      for: try access.addUser(named: "Ada"), at: Date())
        let reader = try access.addressPublisher(for: device).reader
        await push.failNext(1)
        await link.start()
        for _ in 0..<100 {
            if await router.checks > 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let checks = await router.checks
        XCTAssertGreaterThan(checks, 1, "The failed publish should prompt an immediate extra router check.")
        link.manualAddress = "books.example.com:40000"
        try await wait(push, for: 1)
        try await Task.sleep(for: .milliseconds(550))
        let attempts = await push.attempts
        XCTAssertEqual(attempts.count, 2, "The failed publication must not retry after its replacement.")
        let current = try reader.open(try XCTUnwrap(attempts.last), from: link.key, now: Date(), after: attempts[0].issued)
        XCTAssertTrue(current.contains(.init(host: "books.example.com", port: 40000)))
    }

    actor Router: RouterPortMapper {
        var host = "192.0.2.1"
        var checks = 0
        var detected: ContinuousClock.Instant?
        func change() { host = "192.0.2.2" }
        func map(port: UInt16) async throws -> RouterMapping {
            checks += 1
            if host == "192.0.2.2", detected == nil { detected = .now }
            return .init(endpoint: .init(host: host, port: port), method: .natPMP, lifetime: 3600)
        }
        func renew(_ mapping: RouterMapping) async throws -> RouterMapping { try await map(port: mapping.endpoint.port) }
        func unmap(_ mapping: RouterMapping) async {}
    }

    #if os(Linux)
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
            localEndpoints: { _ in [] }, callPushes: push)
        await link.start()
        defer { link.stop() }
        let folder = root.appendingPathComponent("Phone")
        let joined = HubPairing(directory: folder, deviceName: "Phone", addressTransport: push)
        await joined.join(try link.invite(access.addUser(named: "Ada")).url().absoluteString)
        XCTAssertNil(joined.error)
        try await wait(push, for: 1)
        // End the active subscription with a changed mapping. The Hub must check
        // immediately, well before its normal 30-second timer is due.
        let stream = try await joined.subscribe()
        let listening = Task { for try await _ in stream {} }
        await push.failNext(2)
        let started = ContinuousClock.now
        await router.change()
        listening.cancel()
        _ = try? await listening.value
        joined.reconnect()
        for _ in 0..<100 {
            if await router.detected != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let firstCheck = await router.detected
        let detected = try XCTUnwrap(firstCheck)
        try Data().write(to: URL(fileURLWithPath: marker))
        for _ in 0..<200 where FileManager.default.fileExists(atPath: marker) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        let phone = HubPairing(directory: folder, deviceName: "Phone", addressTransport: push)
        XCTAssertEqual(phone.hub?.endpoints.map(\.host), ["192.0.2.1"])
        try await wait(push, for: 2)
        let published = ContinuousClock.now
        await phone.refresh()
        let recovered = ContinuousClock.now
        let attempts = await push.attemptedAt
        XCTAssertEqual(attempts.count, 4)
        if attempts.count == 4 {
            XCTAssertLessThan(attempts[2] - attempts[1], attempts[3] - attempts[2])
        }
        print("Router detection", detected - started, "two failures to publish", published - detected,
              "publish to authenticated status", recovered - published)
        XCTAssertLessThan(recovered - started, .seconds(3))
        XCTAssertLessThan(recovered - published, .seconds(2))
        XCTAssertNil(phone.error)
        XCTAssertEqual(phone.endpoint?.host, "192.0.2.2")
        XCTAssertEqual(phone.hub?.endpoints.map(\.host), ["192.0.2.2"])
        let reads = await push.reads
        XCTAssertEqual(reads, 1)
    }
    #endif
}
