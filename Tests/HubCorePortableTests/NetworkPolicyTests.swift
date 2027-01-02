// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
import HubLink
import HubWire
import NoodleCore
import NoodleRuntime
@testable import HubCore
import XCTest

@MainActor final class NetworkPolicyTests: XCTestCase {
    actor Gate {
        private var paused: CheckedContinuation<Void, Never>?
        private var entered: CheckedContinuation<Void, Never>?
        func pause() async {
            await withCheckedContinuation { paused = $0; entered?.resume(); entered = nil }
        }
        func waitUntilEntered() async {
            if paused != nil { return }
            await withCheckedContinuation { entered = $0 }
        }
        func resume() { paused?.resume(); paused = nil }
    }
    final class Listener: LinkListening, @unchecked Sendable {
        let port: UInt16?
        var bound: String?
        var stopped = false
        var gate: Gate?
        var failure: LinkListenError?
        init(_ port: UInt16) { self.port = port }
        func bind(to host: String?) throws { bound = host }
        func start() async throws {
            await gate?.pause()
            if let failure { throw failure }
        }
        func stop() { stopped = true }
        func disconnectRefused() {}
    }
    final class Factory: @unchecked Sendable {
        var made: [Listener] = []
        var gate: Gate?
        var requested: [UInt16] = []
        var occupiedPort: UInt16?
        let availablePort: UInt16 = 51_000
        func make(_ port: UInt16) -> Listener {
            requested.append(port)
            let result = Listener(port == 0 ? availablePort : port)
            result.gate = gate
            if port == occupiedPort { result.failure = .addressInUse }
            made.append(result)
            return result
        }
    }
    actor Mapper: RouterPortMapper {
        var ports: [UInt16] = []
        var removed = 0
        func map(port: UInt16) async throws -> RouterMapping {
            ports.append(port)
            return .init(endpoint: .init(host: "203.0.113.20", port: port), method: .natPMP, lifetime: 3600)
        }
        func renew(_ mapping: RouterMapping) async throws -> RouterMapping { mapping }
        func unmap(_ mapping: RouterMapping) async { removed += 1 }
    }
    private var root: URL!
    private var access: HubAccess!
    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        access = HubAccess(url: root.appendingPathComponent("access.json"))
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }
    private func service(_ policy: LinkNetwork?, factory: Factory, mapper: Mapper) -> HubLinkService {
        HubLinkService(hubName: "Fixture", directory: root.appendingPathComponent("Link"),
            access: access,
            profiles: HarnessProfilesController(store: HarnessProfileStore(root: root)),
            listen: { _, port, _, _ in factory.make(port) }, network: nil, router: mapper,
            networkPolicy: policy,
            interfaces: { [.init(interface: "lo", address: "127.0.0.1"), .init(interface: "lo", address: "::1"),
                           .init(interface: "lan", address: "192.168.1.20"), .init(interface: "vpn", address: "100.64.0.20")] },
            makeRouter: { _ in mapper })
    }
    /// Another program has the Hub's port: it moves, says so, and tries its own port again at the next start. Until then the
    /// port it moved to stays the same, so paired devices find it.
    func testAHubWhosePortIsTakenSaysSoAndComesBack() async throws {
        let factory = Factory(), mapper = Mapper()
        let usual = LinkEndpoint.defaultPort, other = factory.availablePort
        factory.occupiedPort = usual
        let link = service(nil, factory: factory, mapper: mapper)
        XCTAssertNil(link.portNotice)
        await link.start()
        XCTAssertEqual(factory.requested, [usual, 0])
        XCTAssertEqual(factory.made.first?.stopped, true)
        XCTAssertEqual(link.state, .listening(port: other))
        XCTAssertEqual(link.takenPort, usual)
        XCTAssertEqual(link.portNotice, "Another program had port 38415 at the last start, so port 51000 is used for now. 38415 is tried again at each start.")
        XCTAssertEqual(link.shortPortNotice, "Using port 51000, as 38415 was taken.")
        link.manualAddress = "home.example.com"
        XCTAssertTrue(link.portNotice?.contains("it still leads to 38415. Open 51000 there too") == true)
        link.manualAddress = ""
        XCTAssertEqual(Set(link.endpoints.map(\.port)), [other])
        let mapped = await mapper.ports
        XCTAssertEqual(mapped, [other])
        link.stop()
        XCTAssertNil(link.portNotice)

        let still = Factory(); still.occupiedPort = usual
        let second = service(nil, factory: still, mapper: Mapper())
        await second.start()
        XCTAssertEqual(still.requested, [usual, usual, other], "With the other beside it, then alone, then the one it had")
        XCTAssertEqual(second.state, .listening(port: other))
        second.stop()

        let free = Factory(), third = service(nil, factory: free, mapper: Mapper())
        await third.start()
        XCTAssertEqual(free.requested, [usual, other])
        XCTAssertEqual(third.state, .listening(port: usual))
        XCTAssertEqual(Set(third.endpoints.map(\.port)), [usual], "Devices are told only the usual one")
        XCTAssertNil(third.portNotice)
        XCTAssertNil(third.shortPortNotice)
        third.stop()
    }

    /// The other port stays open beside the usual one until each paired device has been here since, and never keeps the Hub
    /// from its usual one.
    func testTheOtherPortStaysOpenUntilEveryDeviceHasBeenHere() async throws {
        let usual = LinkEndpoint.defaultPort, other = Factory().availablePort
        let ada = try access.addUser(named: "Ada"), long = Date(timeIntervalSinceNow: -86_400)
        let phone = access.addDevice(named: "iPhone", key: LinkIdentity().publicKey, for: ada, at: long)
        let pad = access.addDevice(named: "iPad", key: LinkIdentity().publicKey, for: ada, at: long)
        func start(occupied: UInt16? = nil) async -> [UInt16] {
            let factory = Factory(); factory.occupiedPort = occupied
            let link = service(nil, factory: factory, mapper: Mapper())
            await link.start()
            defer { link.stop() }
            return factory.made.filter { $0.failure == nil && !$0.stopped }.map(\.port!)
        }
        var open = await start(occupied: usual)
        XCTAssertEqual(open, [other])
        open = await start()
        XCTAssertEqual(open, [usual, other])
        access.markSeen(phone, at: Date())
        open = await start()
        XCTAssertEqual(open, [usual, other], "The iPad may know only the other")
        open = await start(occupied: other)
        XCTAssertEqual(open, [usual], "Taken by now, it is not worth moving again")
        access.markSeen(pad, at: Date())
        open = await start()
        XCTAssertEqual(open, [usual])
        open = await start(occupied: other)
        XCTAssertEqual(open, [usual])
    }

    #if !os(Windows)
    /// A port another program has: a plain UDP socket on all addresses.
    private static func foreignSocket() throws -> (descriptor: Int32, port: UInt16) {
        #if canImport(Glibc)
        let kind = Int32(SOCK_DGRAM.rawValue), bindSocket = Glibc.bind
        #else
        // Named in full, as every NSObject has a `bind` of its own here.
        let kind = SOCK_DGRAM, bindSocket = Darwin.bind
        #endif
        let descriptor = socket(AF_INET6, kind, 0)
        var address = sockaddr_in6(), length = socklen_t(MemoryLayout<sockaddr_in6>.size), all = Int32(0)
        address.sin6_family = sa_family_t(AF_INET6)
        #if canImport(Darwin)
        address.sin6_len = UInt8(length)
        #endif
        setsockopt(descriptor, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &all, socklen_t(MemoryLayout<Int32>.size))
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bindSocket(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0 }
        }
        guard descriptor >= 0, bound else { throw LinkError("No socket") }
        return (descriptor, UInt16(bigEndian: address.sin6_port))
    }

    /// With real connections: a phone paired while the Hub was elsewhere finds it after the way back, and learns the usual
    /// port, before the Hub closes the other one.
    func testAPairedPhoneFindsTheHubOnTheWayBack() async throws {
        let root = try XCTUnwrap(root), access = try XCTUnwrap(access)
        func hub(_ name: String, port: UInt16, access: HubAccess) -> HubLinkService {
            #if os(Linux) || os(Windows)
            let listen = QUICListener.listen(certificates: root.appendingPathComponent("\(name) certificates"))
            #else
            let listen = LinkServer.listen
            #endif
            return HubLinkService(hubName: name, directory: root.appendingPathComponent(name), access: access,
                                  profiles: HarnessProfilesController(store: HarnessProfileStore(root: root)), port: port, listen: listen, network: nil,
                                  localEndpoints: { [LinkEndpoint(host: "127.0.0.1", port: $0)] })
        }
        func listening(_ link: HubLinkService) throws -> UInt16 {
            guard case .listening(let port) = link.state else { throw LinkError("Could not listen: \(link.state)") }
            return port
        }
        let (stranger, usual) = try Self.foreignSocket()

        let moved = hub("Mine", port: usual, access: access)
        await moved.start()
        let other = try listening(moved)
        XCTAssertNotEqual(other, usual)
        XCTAssertEqual(moved.takenPort, usual)
        let phone = HubPairing(directory: root.appendingPathComponent("Phone"), deviceName: "iPhone")
        await phone.join(try moved.invite(access.addUser(named: "Ada")).url().absoluteString)
        XCTAssertNil(phone.error)
        XCTAssertEqual(phone.hub?.endpoints.map(\.port), [other])
        moved.stop()
        close(stranger)

        for _ in 1...2 {
            try await Task.sleep(for: .milliseconds(20))
            let back = hub("Mine", port: usual, access: access)
            await back.start()
            XCTAssertEqual(try listening(back), usual)
            XCTAssertNil(back.portNotice)
            phone.reconnect()
            await phone.refresh()
            XCTAssertNil(phone.error)
            XCTAssertEqual(phone.hub?.endpoints.map(\.port), [usual])
            back.stop()
        }
    }
    #endif

    func testAnOccupiedExplicitBindingDoesNotSelectAnotherPort() async {
        let factory = Factory(), mapper = Mapper()
        let defaultPort = LinkEndpoint.defaultPort
        factory.occupiedPort = defaultPort
        let link = service(LinkNetwork(bindings: [.init(interface: "lan", port: defaultPort)]), factory: factory, mapper: mapper)
        await link.start()
        guard case .failed = link.state else { return XCTFail("An occupied explicit binding did not fail") }
        XCTAssertEqual(factory.requested, [defaultPort])
        XCTAssertTrue(link.endpoints.isEmpty)
    }

    func testDefaultPolicyBindsOnlyLoopbackAndIgnoresOldPersistedRouterSettings() async throws {
        let factory = Factory(), mapper = Mapper(), link = service(.localOnly, factory: factory, mapper: mapper)
        link.manualAddress = "old.example.com"
        link.opensRouterPort = true
        await link.start()
        XCTAssertEqual(factory.made.map(\.bound), ["127.0.0.1", "::1"])
        XCTAssertEqual(link.endpoints.map(\.host), ["127.0.0.1", "::1"])
        let calls = await mapper.ports
        XCTAssertTrue(calls.isEmpty)
        link.stop()
    }
    func testOnlySelectedBindingsAndAdditionalAddressesAreAdvertised() async throws {
        let factory = Factory(), mapper = Mapper()
        let policy = LinkNetwork(bindings: [.init(interface: "vpn", port: 39000)], addresses: [.init(host: "hub.example.com", port: 443)])
        let link = service(policy, factory: factory, mapper: mapper)
        await link.start()
        XCTAssertEqual(link.endpoints, [.init(host: "100.64.0.20", port: 39000), .init(host: "hub.example.com", port: 443)])
        XCTAssertEqual(factory.made.map(\.bound), ["100.64.0.20"])
        link.stop()
        XCTAssertTrue(factory.made.allSatisfy(\.stopped))
        XCTAssertTrue(link.endpoints.isEmpty)
    }
    func testRouterMappingIsRequestedOnlyForEnabledBindings() async throws {
        let factory = Factory(), mapper = Mapper()
        let policy = LinkNetwork(bindings: [.init(interface: "lan", port: 38415, openRouterPort: true),
                                            .init(interface: "vpn", port: 39000)])
        let link = service(policy, factory: factory, mapper: mapper)
        await link.start()
        let calls = await mapper.ports
        XCTAssertEqual(calls, [38415])
        XCTAssertTrue(link.endpoints.contains(.init(host: "203.0.113.20", port: 38415)))
        link.stop()
    }
    func testMissingInterfaceDoesNotStartAnyListenerOrAdvertiseAdditionalNames() async throws {
        let factory = Factory(), mapper = Mapper()
        let policy = LinkNetwork(bindings: [.init(interface: "missing", port: 38415)], addresses: [.init(host: "hub.example.com", port: 443)])
        let link = service(policy, factory: factory, mapper: mapper)
        await link.start()
        guard case .failed = link.state else { return XCTFail("Missing binding did not fail") }
        XCTAssertTrue(factory.made.isEmpty)
        XCTAssertTrue(link.endpoints.isEmpty)
    }
    func testStoppingDuringStartupCannotReopenOrAdvertiseTheListener() async throws {
        let factory = Factory(), mapper = Mapper(), gate = Gate()
        factory.gate = gate
        let link = service(LinkNetwork(bindings: [.init(interface: "vpn", port: 38415)]), factory: factory, mapper: mapper)
        let starting = Task { await link.start() }
        await gate.waitUntilEntered()
        link.stop()
        await gate.resume()
        await starting.value
        XCTAssertEqual(link.state, .stopped)
        XCTAssertTrue(link.endpoints.isEmpty)
        XCTAssertTrue(factory.made.allSatisfy(\.stopped))
    }
}
