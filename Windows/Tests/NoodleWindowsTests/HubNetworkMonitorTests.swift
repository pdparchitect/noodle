// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Dispatch
import Foundation
import HubLink
import NoodleCore
import Testing
import WinSDK
@testable import NoodleWindowsApp

@MainActor struct HubNetworkMonitorTests {
    @Test func concurrentIdentityCreatorsKeepTheSameKeys() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = root.appendingPathComponent("identity")
        try await withThrowingTaskGroup(of: LinkIdentity.self) { group in
            for _ in 0..<8 { group.addTask { try LinkIdentity.loadOrCreate(at: key) } }
            let first = try #require(try await group.next())
            for try await other in group {
                #expect(other.publicKey == first.publicKey)
                #expect(other.postQuantumPrivateKey?.publicKey.rawRepresentation == first.postQuantumPrivateKey?.publicKey.rawRepresentation)
            }
        }
    }

    @Test func listenerReportsUnwritableKeyBeforeStarting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = root.appendingPathComponent("link-key.pem")
        try FileManager.default.createDirectory(at: key, withIntermediateDirectories: true)
        do {
            _ = try QUICListener.listen(certificates: root)(LinkIdentity(), 0, { _ in false }) { _, _ in .response(Data()) }
            Issue.record("Listener ignored a failed key write")
        } catch {
            #expect((error as NSError).userInfo[NSFilePathErrorKey] as? String == key.path)
        }
    }

    @Test func listenerRetriesBrieflyLockedKey() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let listener = try QUICListener.listen(certificates: root)(LinkIdentity(), 0, { _ in false }) { _, _ in .response(Data()) }
        defer { listener.stop() }
        try listener.bind(to: "127.0.0.1")
        let key = root.appendingPathComponent("link-key.pem")
        let handle = try #require(key.path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        })
        try #require(handle != INVALID_HANDLE_VALUE)
        let value = UInt(bitPattern: handle)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(80)) {
            CloseHandle(HANDLE(bitPattern: value))
        }
        try await listener.start()
        #expect(listener.port != nil)
    }

    /// Go through the real window procedure. No sleep, network reconfiguration or tray icon needed.
    @Test func powerAndIPHelperMessagesReachTheSameMonitor() throws {
        let shell = Notifier.shell
        var window: HWND?
        Notifier.shell = { _, data in window = data.hWnd; return true }
        defer { Notifier.shell = shell }
        let notifier = Notifier()
        defer { notifier.remove() }
        var foreground: [Bool] = []
        var refreshes = 0
        notifier.watchNetwork(foreground: { foreground.append($0) }) { _, refresh in
            if refresh { refreshes += 1 }
        }
        let monitor = try #require(notifier.network)
        let handle = try #require(window)
        #expect(monitor.handles.count == 3)
        _ = SendMessageW(handle, UINT(WM_ACTIVATEAPP), 0, 0)
        _ = SendMessageW(handle, UINT(WM_ACTIVATEAPP), 1, 0)
        #expect(Array(foreground.suffix(2)) == [false, true])
        #expect(refreshes == 0)
        #expect(monitor.pending == nil)
        _ = SendMessageW(handle, HubNetworkMonitor.message, 0, 0)
        let timer = try #require(monitor.pending)
        _ = SendMessageW(handle, UINT(WM_POWERBROADCAST), WPARAM(PBT_APMRESUMEAUTOMATIC), 0)
        #expect(monitor.pending == timer)
        notifier.remove()
        #expect(foreground.last == false)
        #expect(timer.isCancelled)
        #expect(monitor.handles.isEmpty)
    }

    @Test func windowsNetworkTypes() {
        #expect(HubNetworkMonitor.network(71) == .wifi)
        #expect(HubNetworkMonitor.network(6) == .wired)
        #expect(HubNetworkMonitor.network(243) == .cellular)
        #expect(HubNetworkMonitor.network(244) == .cellular)
        #expect(HubNetworkMonitor.network(131) == .other)
    }

    @Test func duplicatesAndPrivacyRotationKeepTheConnectionButSleepAlwaysCounts() async {
        var calls = 0
        var addresses = ["2001:db8::1", "2001:db8::2"]
        let monitor = HubNetworkMonitor(window: nil, snapshot: {
            let interfaces = addresses.map { LinkInterfaceAddress(interface: "Wi-Fi", address: $0) }
            return (HubNetworkChanges(interfaces: interfaces, routes: ["A"], activeInterfaces: ["Wi-Fi"]), .wifi)
        }) { _, refresh in
            if refresh { calls += 1 }
        }
        monitor.signal()
        monitor.signal()
        await monitor.pending?.value
        #expect(calls == 0)
        for next in [["2001:db8::2", "2001:db8::3"], ["2001:db8::3"]] {
            addresses = next
            monitor.signal()
            await monitor.pending?.value
            #expect(calls == 0)
        }
        monitor.signal()
        monitor.signal(resumed: true)
        monitor.signal()
        await monitor.pending?.value
        #expect(calls == 1)
        monitor.signal(resumed: true)
        let pending = monitor.pending
        monitor.stop()
        await pending?.value
        #expect(calls == 1)
    }

    /// The offline Hub is deliberately first. A changed gateway must break the second Hub's
    /// minute-long retry delay and reach it without waiting through the first Hub's timeout.
    @Test func newPathWhileBackingOffReachesTheSecondHubIndependently() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Hubs")
        var saved: [String] = []
        let memberships = HubMemberships(directory: directory, deviceName: "Test") { bytes, file in
            try AtomicFile.write(bytes, to: file)
            saved.append(file.lastPathComponent)
        }
        let offline = try await join(memberships, name: "Offline", root: root)
        defer { offline.stop() }
        let online = try await join(memberships, name: "Online", root: root)
        offline.stop()
        defer { online.stop() }
        try #require(memberships.hubs.count == 2)
        #expect(saved == ["hub.json", "status.json", "hub.json", "status.json"])
        let restored = HubMemberships(directory: directory, deviceName: "Test", save: AtomicFile.write)
        #expect(restored.hubs.compactMap { $0.status?.hubName }.sorted() == ["Offline", "Online"])
        let pairing = memberships.hubs[1]
        #expect(pairing.status?.planName == "Joined")
        let wait = Wait()
        var attempts = 0
        let following = Task {
            await pairing.follow(pause: { _ in try await wait.begin() }) {
                attempts += 1
                guard attempts > 1 else { return false }
                // Keep the second subscription open. A duplicate notification must leave it alone.
                try? await Task.sleep(for: .seconds(60))
                return true
            }
        }
        defer { following.cancel() }
        let start = ContinuousClock.now
        while await !wait.waiting, ContinuousClock.now - start < .seconds(5) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await wait.waiting)
        var gateway = "A"
        let monitor = HubNetworkMonitor(window: nil, snapshot: {
            (HubNetworkChanges(interfaces: [], routes: [gateway]), gateway == "A" ? .wired : .wifi)
        }) { kind, refresh in
            memberships.setNetwork(kind)
            if refresh { memberships.networkChanged() }
        }
        defer { monitor.stop() }
        gateway = "B"
        monitor.signal()
        monitor.signal()
        let end = ContinuousClock.now + .seconds(5)
        while (attempts < 2 || pairing.status?.planName != "Refreshed"), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(attempts == 2)
        #expect(pairing.status?.planName == "Refreshed")
        #expect(memberships.hubs[0].status?.planName == "Joined")
        let report = pairing.routeHistory.report()
        #expect(report.contains("wifi Address 1 reply answered"))
        #expect(!report.contains("127.0.0.1"))
        #expect(!report.contains("Online"))
        memberships.setForeground(true)
        memberships.setForeground(false)
        memberships.setForeground(true)
        monitor.signal()
        await monitor.pending?.value
        #expect(attempts == 2)
        #expect(pairing.routeHistory.report() == report)
        // Resume on the same path probes this loopback connection without replacing it.
        monitor.signal(resumed: true)
        let resumed = ContinuousClock.now + .seconds(4)
        while pairing.routeHistory.report() == report, ContinuousClock.now < resumed {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(pairing.routeHistory.report() != report)
        #expect(attempts == 2)
    }

    private actor Wait {
        var waiting = false
        func begin() async throws {
            waiting = true
            try await Task.sleep(for: .seconds(60))
        }
    }

    private func join(_ memberships: HubMemberships, name: String, root: URL) async throws -> any LinkListening {
        let identity = LinkIdentity()
        let listener = try QUICListener.listen(certificates: root.appendingPathComponent(name))(identity, 0, { _ in true }) { _, data in
            let plan = if case .success(.status) = LinkProtocol.decode(data) { "Refreshed" } else { "Joined" }
            return .response(LinkProtocol.encode(.status(LinkStatus(hubName: name, userName: "Test", planName: plan,
                                                                    harnesses: [], endpoints: []))))
        }
        do {
            try listener.bind(to: "127.0.0.1")
            try await listener.start()
            let endpoint = LinkEndpoint(host: "127.0.0.1", port: try #require(listener.port))
            let invitation = LinkInvitation(hubName: name, hubKey: identity.publicKey, endpoints: [endpoint], userName: "Test",
                                            joinKey: LinkIdentity().privateKey.rawRepresentation, expires: Date().addingTimeInterval(600))
            await memberships.join(invitation.url().absoluteString, deviceEndpoints: [endpoint])
            try #require(memberships.joinError == nil, "Joining \(name)")
            return listener
        } catch {
            listener.stop()
            throw error
        }
    }
}
