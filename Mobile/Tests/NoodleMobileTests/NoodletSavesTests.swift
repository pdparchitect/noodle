// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import NoodletRuntime
import Synchronization
import Testing

@MainActor struct NoodletSavesTests {
    private actor Hub {
        let item: LinkNoodlet
        var received: [(UUID, NoodletStoreCall)] = []
        var forget = false
        var entries: [NoodletEntry] = []
        var slow = false
        var readValue = "bmV3"
        func changed() { readValue = "Yg==" }
        var offline = false
        func inventory(_ names: [String], size: Int = 3) {
            entries = names.map { NoodletEntry(path: $0, size: size, modified: "2027-01-01T00:00:00Z") }
        }
        func delay() { slow = true }
        func disconnect() { offline = true }
        var full = false
        func fill() { full = true }
        var reply: NoodletValue = .bool(true)
        var during: (@Sendable () async throws -> Void)?

        init(_ item: LinkNoodlet) { self.item = item }
        func configure(forget: Bool = false, reply: NoodletValue = .bool(true),
                       during: (@Sendable () async throws -> Void)? = nil) {
            self.forget = forget
            self.reply = reply
            self.during = during
        }

        func answer(_ request: LinkRequest) async throws -> LinkResponse {
            if case .ownNoodlet = request { return .noodlet(item) }
            guard case .noodletCall(let piece) = request else { throw LinkError("Unexpected request") }
            let call = try JSONDecoder().decode(NoodletStoreCall.self, from: piece.data)
            received.append((piece.id, call))
            if offline { throw LinkError("Offline", isUnreachable: true) }
            if slow { try await Task.sleep(for: .seconds(10)) }
            if call.operation == "list" || call.operation == "personalList" {
                return .noodletAnswer(try JSONEncoder().encode(NoodletValue.entries(entries)))
            }
            if full { throw LinkError("The owner’s storage is full.") }
            if let during { self.during = nil; try await during() }
            if forget { forget = false; throw LinkError(LinkProtocol.noodletForgotten) }
            let result = call.isWrite ? reply : NoodletValue.text(readValue)
            return .noodletAnswer(try JSONEncoder().encode(result))
        }
    }

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let id = UUID()
    private var grant: LinkNoodlet {
        var item = LinkNoodlet(grant: UUID(), noodletID: id, revision: "v", byteCount: 0, manifest: Data())
        item.personalStore = true
        item.replaySafeWrites = true
        return item
    }

    private func online(_ hub: Hub) async throws -> NoodletDataLink {
        let session = try await LinkNoodletSession.open(.own(.noodlet(id))) { try await hub.answer($0) }
        return NoodletDataLink(id: id, connected: { true }, session: { session })
    }

    private func prepare(_ local: NoodletSaves, names: [String] = []) async throws {
        let hub = Hub(grant)
        await hub.inventory(names)
        try await local.granted(grant)
        try await local.prepare(using: online(hub))
    }

    private func offline(_ local: NoodletSaves) -> PhoneNoodletStore {
        PhoneNoodletStore(supportsPersonalStore: true,
                          link: NoodletDataLink(id: id, connected: { false }, session: { throw LinkError("Offline") }),
                          saves: local)
    }

    @Test func yesterdayLostToTodayInBothStoresAfterRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let yesterday = Date().addingTimeInterval(-86400)
        let first = NoodletSaves(folder: folder, now: { yesterday })
        try await prepare(first)
        for operation in ["personalWrite", "write"] {
            let reply = try await offline(first).perform(.init(operation: operation, path: "scores/a", data: "b2xk"))
            #expect(reply == .bool(true))
        }
        let second = NoodletSaves(folder: folder)
        let hub = Hub(grant)
        await hub.configure(reply: .text("overtaken"))
        await second.resume(using: try await online(hub))
        let calls = await hub.received.map(\.1)
        #expect(calls.count == 4)
        #expect(Set(calls.map(\.operation)) == ["read", "write", "personalRead", "personalWrite"])
        #expect(calls.filter(\.isWrite).allSatisfy { ($0.writeAge ?? 0) >= 86400 })
        for operation in ["personalRead", "read"] {
            let value = try await offline(second).perform(.init(operation: operation, path: "scores/a"))
            #expect(value == .text("bmV3"))
        }
        await second.resume(using: try await online(hub))
        let count = await hub.received.count
        #expect(count == 4)
    }

    @Test func retryReusesEditWithFreshAgeAndRequestID() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = Mutex(Date())
        let local = NoodletSaves(folder: folder, now: { clock.withLock { $0 } })
        try await prepare(local)
        _ = try await offline(local).perform(.init(operation: "write", path: "x", data: "YQ=="))
        clock.withLock { $0.addTimeInterval(-1) }
        let hub = Hub(grant)
        await hub.configure(forget: true) { clock.withLock { $0.addTimeInterval(11) } }
        await local.resume(using: try await online(hub))
        let calls = await hub.received
        #expect(calls.count == 2)
        #expect(calls.first?.0 != calls.last?.0)
        #expect(calls.first?.1.writeID != nil && calls.first?.1.writeID == calls.last?.1.writeID)
        #expect(calls.first?.1.writeAge == 0 && calls.last?.1.writeAge == 10)
    }

    @Test func lateReplyCannotClearNewerSave() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local)
        let page = offline(local)
        for (write, read, result) in [("write", "read", NoodletValue.bool(true)), ("personalWrite", "personalRead", .text("overtaken"))] {
            _ = try await page.perform(.init(operation: write, path: "x", data: "YQ=="))
            let hub = Hub(grant)
            await hub.configure(reply: result) {
                _ = try await page.perform(.init(operation: write, path: "x", data: "Yg=="))
            }
            await local.resume(using: try await online(hub))
            let saved = try await page.perform(.init(operation: read, path: "x"))
            #expect(saved == .text("Yg=="))
            await hub.configure()
            await local.resume(using: try await online(hub))
            let calls = await hub.received
            #expect(calls.count == 2 && calls.last?.1.data == "Yg==")
            #expect(calls.first?.1.writeID != calls.last?.1.writeID)
        }
    }

    @Test func expiredEditAnnouncedAndNewerEditKept() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = Mutex(Date())
        let first = NoodletSaves(folder: folder, now: { clock.withLock { $0 } })
        try await prepare(first)
        _ = try await offline(first).perform(.init(operation: "write", path: "x", data: "YQ=="))
        clock.withLock { $0.addTimeInterval(100) }
        _ = try await offline(first).perform(.init(operation: "personalWrite", path: "x", data: "Yg=="))
        clock.withLock { $0.addTimeInterval(NoodletSaves.lifetime - 50) }
        let expired = Mutex(false)
        let next = NoodletSaves(folder: folder, now: { clock.withLock { $0 } }, changed: { status in
            expired.withLock { $0 = status.expired }
        })
        let hub = Hub(grant)
        await next.resume(using: try await online(hub))
        let calls = await hub.received
        #expect(calls.count == 1 && calls.first?.1.operation == "personalWrite")
        #expect(expired.withLock { $0 })
        try await next.acknowledgeExpiry()
        #expect(!expired.withLock { $0 })
    }

    @Test func disabledReplayAndMissingListingPreserveOnlyPending() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local, names: ["clean"])
        let hub = Hub(grant)
        _ = try await local.perform(.init(operation: "read", path: "clean"), using: online(hub))
        let clean = try await offline(local).perform(.init(operation: "read", path: "clean"))
        #expect(clean == .text("bmV3"))
        _ = try await offline(local).perform(.init(operation: "personalWrite", path: "x", data: "YQ=="))
        var old = grant
        old.replaySafeWrites = nil
        let legacy = Hub(old)
        await local.resume(using: try await online(legacy))
        let blocked = await legacy.received.isEmpty
        #expect(blocked)
        try await local.hide()
        let hidden = try? await offline(local).perform(.init(operation: "personalRead", path: "x"))
        #expect(hidden == nil)
        let again = NoodletSaves(folder: folder)
        let removed = try? await offline(again).perform(.init(operation: "read", path: "clean"))
        #expect(removed == nil)
        await again.resume(using: try await online(hub))
        let calls = await hub.received
        #expect(calls.count == 2 && calls.last?.1.operation == "personalWrite")
    }

    @Test func secretActionsNeverReachDiskAndUpgradedGrantPersists() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        let hub = Hub(grant)
        let page = PhoneNoodletStore(supportsPersonalStore: false, link: try await online(hub), saves: local)
        for action in ["get", "set", "names", "delete"] {
            _ = try await page.perform(.init(operation: "secret", action: action, name: "key", value: "secret"))
        }
        let remote = await hub.received
        #expect(remote.count == 4 && !FileManager.default.fileExists(atPath: folder.path))
        let before = try await local.personalStore()
        try await prepare(local)
        let after = try await NoodletSaves(folder: folder).personalStore()
        #expect(!before && after)
    }

    @Test func reconnectRefreshesBothStoresAndLeavesUnsentUpdatesAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local, names: ["x"])
        let hub = Hub(grant)
        for op in ["read", "personalRead"] {
            _ = try await local.perform(.init(operation: op, path: "x"), using: online(hub))
        }
        _ = try await offline(local).perform(.init(operation: "write", path: "other", data: "YQ=="))
        let fresh = Hub(grant)
        await fresh.inventory(["x"])
        await local.refresh(using: try await online(fresh))
        let reads = await fresh.received.filter { $0.1.path != nil }
        #expect(reads.count == 2 && Set(reads.map { $0.1.operation }) == ["read", "personalRead"])
        let list = try await offline(local).perform(.init(operation: "list", path: "oth"))
        guard case .entries(let entries) = list else { throw AppletError("Missing list") }
        #expect(entries.map(\.path) == ["other"])
    }

    @Test func quotaFailureIsVisibleAndRemainsRetryable() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let status = Mutex(NoodletSaves.Status())
        let local = NoodletSaves(folder: folder, changed: { update in status.withLock { $0 = update } })
        try await prepare(local)
        _ = try await offline(local).perform(.init(operation: "write", path: "x", data: "YQ=="))
        let hub = Hub(grant)
        await hub.fill()
        await local.resume(using: try await online(hub))
        #expect(status.withLock { $0.waiting && $0.problem?.contains("full") == true })
        await local.resume(using: try await online(Hub(grant)))
        #expect(status.withLock { !$0.waiting && $0.problem == nil })
    }

    @Test func olderPackageCannotInventProgressBeforeAFullList() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await local.granted(grant)
        let read = NoodletStoreCall(operation: "read", path: "progress")
        let reset = NoodletStoreCall(operation: "write", path: "progress", data: "YQ==")
        let stale = Hub(grant)
        await stale.disconnect()
        let lost = try await online(stale)
        let prepared: Void? = try? await local.prepare(using: lost)
        let missing = try? await local.perform(read, using: lost)
        let blind = try? await local.perform(reset, using: lost)
        let ready = try await local.readyOffline()
        #expect(prepared == nil && missing == nil && blind == nil && !ready)
        let hub = Hub(grant)
        await hub.inventory(["progress"])
        let link = try await online(hub)
        try await local.prepare(using: link)
        let skipped = try? await offline(local).perform(reset)
        let premature = try await local.readyOffline()
        #expect(skipped == nil && !premature)
        await local.refresh(using: link)
        let after = NoodletSaves(folder: folder)
        let warmed = try await after.readyOffline()
        #expect(warmed)
        let saved = try await offline(after).perform(read)
        let absent = try await offline(after).perform(.init(operation: "read", path: "new"))
        let writes = await hub.received.filter { $0.1.isWrite }
        #expect(saved == .text("bmV3") && absent == .null && writes.isEmpty)
    }

    @Test func tenSecondHubDelayDoesNotBlockCachedReadsOrStartARefreshLoop() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local, names: ["progress"])
        let call = NoodletStoreCall(operation: "read", path: "progress")
        _ = try await local.perform(call, using: online(Hub(grant)))
        let hub = Hub(grant)
        await hub.changed()
        await hub.delay()
        let page = PhoneNoodletStore(supportsPersonalStore: true, link: try await online(hub), saves: local)
        async let refreshed = page.prepareChange((path: "progress", personal: false, pageID: nil))
        let deadline = ContinuousClock.now + .seconds(20)
        while await hub.received.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await hub.received.count == 1)
        let start = ContinuousClock.now
        let hit = try await page.perform(call)
        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(1) && hit == .text("bmV3"))
        let notice = await refreshed
        let current = try await page.perform(call)
        let calls = await hub.received
        #expect(notice && current == .text("Yg==") && calls.count == 1)
    }

    @Test func twoThousandSharedFilesStillAllowDirectOnlineWrites() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        var shared = grant
        shared.personalStore = false
        try await local.granted(shared)
        let hub = Hub(shared)
        await hub.inventory((0..<2000).map { String(format: "%04d", $0) })
        let link = try await online(hub)
        try await local.prepare(using: link)
        let save = NoodletStoreCall(operation: "write", path: "1999", data: "YQ==")
        let denied = try? await offline(local).perform(save)
        let ok = try await local.perform(save, using: link)
        let hidden = try? await offline(local).perform(.init(operation: "read", path: "1999"))
        let calls = await hub.received
        #expect(denied == nil && hidden == nil && ok == .bool(true))
        #expect(calls.count == 2 && calls.last?.1 == save)
    }

    @Test func liveChangeDoesNotOverwriteOrAnnounceAnUnsentSave() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local)
        let hub = Hub(grant)
        let page = PhoneNoodletStore(supportsPersonalStore: true, link: try await online(hub), saves: local)
        _ = try await offline(local).perform(.init(operation: "personalWrite", path: "x", data: "YQ=="))
        let notice = await page.prepareChange((path: "x", personal: true, pageID: nil))
        let shared = await page.prepareChange((path: "x", personal: false, pageID: nil))
        let own = try await page.perform(.init(operation: "personalRead", path: "x"))
        let other = try await page.perform(.init(operation: "read", path: "x"))
        #expect(!notice && shared && own == .text("YQ==") && other == .text("bmV3"))
    }

    @Test func emptyListDuringRestartKeepsTheRunningStoreUntilConfirmedRemoval() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local)
        let page = offline(local)
        let read = NoodletStoreCall(operation: "personalRead", path: "level")
        _ = try await page.perform(.init(operation: "personalWrite", path: "level", data: "YQ=="))
        for unavailable in [true, nil] as [Bool?] {
            if NoodletSaves.authoritative(unavailable: unavailable, empty: true) { try await local.hide() }
            let value = try await page.perform(read)
            #expect(value == .text("YQ=="))
        }
        if NoodletSaves.authoritative(unavailable: false, empty: true) { try await local.hide() }
        let hidden = try? await page.perform(read)
        #expect(hidden == nil)
    }

    @Test func originSurvivesRelaunchAndRenewalForBothStores() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local)
        let first = offline(local), second = offline(local)
        var shared = NoodletStoreCall(operation: "write", path: "x", data: "YQ==")
        shared.pageID = second.pageID // Only the host can supply the writer.
        _ = try await first.perform(shared)
        _ = try await second.perform(.init(operation: "personalWrite", path: "x", data: "Yg=="))
        let hub = Hub(grant)
        await hub.configure(forget: true)
        let reopened = NoodletSaves(folder: folder)
        await reopened.resume(using: try await online(hub))
        let calls = await hub.received.map(\.1)
        #expect(calls.count == 3)
        #expect(first.pageID != second.pageID)
        #expect(calls.allSatisfy { $0.pageID == ($0.isPersonal ? second.pageID : first.pageID) })
    }

    @Test func otherWindowReceivesTheEventBeforeAndAfterTheReplyEvenOnACacheHit() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local)
        let hub = Hub(grant)
        let link = try await online(hub)
        let first = PhoneNoodletStore(supportsPersonalStore: true, link: link, saves: local)
        let second = PhoneNoodletStore(supportsPersonalStore: true, link: link, saves: local)
        let event: HubPairing.NoodletChange = (path: "x", personal: false, pageID: first.pageID)
        let early = Mutex(false)
        await hub.configure {
            let received = await second.prepareChange(event)
            early.withLock { $0 = received }
        }
        _ = try await first.perform(.init(operation: "write", path: "x", data: "bmV3"))
        await local.resume(using: link)
        let suppressed = await first.prepareChange(event)
        let delivered = await second.prepareChange(event)
        let value = try await second.perform(.init(operation: "read", path: "x"))
        #expect(early.withLock { $0 })
        #expect(!suppressed && delivered && value == .text("bmV3"))
    }

    @Test func disablingWhileAccountStatusLagsPreservesUnsentEdits() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = NoodletSaves(folder: folder)
        try await prepare(local)
        _ = try await offline(local).perform(.init(operation: "write", path: "x", data: "YQ=="))
        let retire = NoodletSaves.authoritative(unavailable: false, disabled: true, empty: true)
        #expect(!retire)
        if retire { try await local.hide() }
        let hub = Hub(grant)
        await local.resume(using: try await online(hub))
        let calls = await hub.received
        #expect(calls.count == 1 && calls.first?.1.data == "YQ==")
    }
}
