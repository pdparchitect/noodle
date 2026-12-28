// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class LinkListenerSetTests: XCTestCase {
    private final class Listener: LinkListening, @unchecked Sendable {
        var port: UInt16? = 38415
        var bound: String?
        var stopped = false
        var fails = false
        func bind(to host: String?) throws { bound = host }
        func start() async throws { if fails { throw LinkError("fixture binding failure") } }
        func stop() { stopped = true }
        func disconnectRefused() {}
    }
    private final class Factory: @unchecked Sendable {
        var listeners: [Listener] = []
        func make() -> Listener { let next = Listener(); next.fails = listeners.count == 1; listeners.append(next); return next }
    }

    func testEveryListenerReceivesItsResolvedAddressAndFailureClosesAll() async throws {
        let bindings = try LinkNetwork.localOnly.resolve(interfaces: [.init(interface: "lo", address: "127.0.0.1"), .init(interface: "lo", address: "::1")])
        let factory = Factory()
        let group = LinkListenerSet(identity: LinkIdentity(), bindings: bindings, listen: { _, _, _, _ in factory.make() },
                                    admits: { _ in false }, handler: { _, _ in .response(Data()) })
        do { try await group.start(); XCTFail("A failed listener was ignored") } catch {}
        XCTAssertEqual(factory.listeners.map(\.bound), ["127.0.0.1", "::1"])
        XCTAssertTrue(factory.listeners.allSatisfy(\.stopped))
        XCTAssertTrue(group.bindings.isEmpty, "A partial start must advertise nothing")
    }

    func testStartingAnActiveListenerSetDoesNotReplaceItsListeners() async throws {
        let network = LinkNetwork(bindings: [.init(interface: "127.0.0.1", port: 38415)])
        let bindings = try network.resolve(interfaces: [.init(interface: "lo", address: "127.0.0.1")])
        let factory = Factory()
        let group = LinkListenerSet(identity: LinkIdentity(), bindings: bindings, listen: { _, _, _, _ in factory.make() },
                                    admits: { _ in false }, handler: { _, _ in .response(Data()) })
        defer { group.stop() }

        try await group.start()
        try await group.start()

        XCTAssertEqual(factory.listeners.count, 1)
        XCTAssertEqual(group.bindings, bindings)
        group.stop()
        XCTAssertTrue(factory.listeners.allSatisfy(\.stopped))
    }

    func testTheDefaultProtocolImplementationRefusesRestrictedBindings() {
        final class OldListener: LinkListening, @unchecked Sendable {
            var port: UInt16? { 38415 }
            func start() async throws {}
            func stop() {}
            func disconnectRefused() {}
        }
        XCTAssertThrowsError(try OldListener().bind(to: "127.0.0.1"))
    }
}
