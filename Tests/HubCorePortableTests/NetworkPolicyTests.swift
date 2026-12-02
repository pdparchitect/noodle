import Foundation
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
        init(_ port: UInt16) { self.port = port }
        func bind(to host: String?) throws { bound = host }
        func start() async throws { await gate?.pause() }
        func stop() { stopped = true }
        func disconnectRefused() {}
    }
    final class Factory: @unchecked Sendable {
        var made: [Listener] = []
        var gate: Gate?
        func make(_ port: UInt16) -> Listener { let result = Listener(port); result.gate = gate; made.append(result); return result }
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
    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }
    private func service(_ policy: LinkNetwork, factory: Factory, mapper: Mapper) -> HubLinkService {
        HubLinkService(hubName: "Fixture", directory: root.appendingPathComponent("Link"),
            access: HubAccess(url: root.appendingPathComponent("access.json")),
            profiles: HarnessProfilesController(store: HarnessProfileStore(root: root)),
            listen: { _, port, _, _ in factory.make(port) }, network: nil,
            networkPolicy: policy,
            interfaces: { [.init(interface: "lo", address: "127.0.0.1"), .init(interface: "lo", address: "::1"),
                           .init(interface: "lan", address: "192.168.1.20"), .init(interface: "vpn", address: "100.64.0.20")] },
            makeRouter: { _ in mapper })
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
