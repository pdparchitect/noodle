// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import Foundation
import HubCompanions
import HubCore
import NoodleCore
import XCTest

/// A Hub on any host lends browsers the same way, through whatever transport it is given.
@MainActor final class HubBrowsersPortableTests: XCTestCase {
    private final class Provider: @unchecked Sendable {
        private let lock = NSLock()
        private var browsers: [RemoteBrowser] = []
        private(set) var watched: [UUID] = []
        var idle: [BrowserIdleNotice] = []
        func call(_ request: BrowserRequest) throws -> BrowserResponse {
            lock.withLock {
                var response = BrowserResponse()
                switch request.operation {
                case .create:
                    let made = RemoteBrowser(id: UUID(), name: request.profile?.name ?? "")
                    browsers.append(made); response.browser = made
                case .delete: browsers.removeAll { $0.id == request.browserID }
                case .list: response.browsers = browsers; response.features = [SurfaceSocket.feature]
                case .idle: response.idle = idle
                default: break
                }
                return response
            }
        }
        func watch(_ request: BrowserRequest) throws -> SurfaceSocket {
            lock.withLock { watched.append(request.browserID!) }
            throw BrowserError("Nobody is there.")
        }
    }

    func testABrowserReachesOnlyItsOwnersBotsOnceAssigned() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-browsers-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let access = HubAccess(url: root.appendingPathComponent("access.json")), provider = Provider()
        let ada = try access.addUser(named: "Ada"), bob = try access.addUser(named: "Bob")
        access.setBrowserLimit(1, in: access.plans[0])
        let bot = UUID()
        access.setOwner(ada, ofBot: bot)
        let handed = ToolAssignmentStore()
        let browsers = HubBrowsers(root: root, access: access, tools: ToolProviderRegistry(), assignments: handed,
                                   stagingRoot: { root }, call: { try provider.call($0) }, openSurface: { try provider.watch($0) })
        var notes: [UUID] = []
        browsers.onNote = { bot, _ in notes.append(bot) }

        let made = try await browsers.create(BrowserDraft(name: "Work"), for: ada)
        XCTAssertEqual(browsers.assigned(to: bot, for: ada), [])
        do { _ = try await browsers.create(BrowserDraft(name: "Another"), for: ada); XCTFail("Made past the plan's limit") } catch {}
        XCTAssertThrowsError(try browsers.assign([made.id], to: bot, for: bob))
        try browsers.assign([made.id], to: bot, for: ada)
        XCTAssertEqual(browsers.assigned(to: bot, for: ada), [made.id])
        XCTAssertEqual(notes, [bot])

        do { _ = try await browsers.openSurface(browser: made.id, tab: UUID(), for: bob); XCTFail("Bob watched Ada's browser") } catch {}
        XCTAssertEqual(provider.watched, [])
        do { _ = try await browsers.openSurface(browser: made.id, tab: UUID(), for: ada); XCTFail("Nobody was there") }
        catch { XCTAssertEqual(error.localizedDescription, "Nobody is there.") }
        XCTAssertEqual(provider.watched, [made.id])

        // Left out of Ada's plan: her devices list none, she can't use it, and her bot loses it until it is back.
        XCTAssertEqual(handed.assignments(for: bot).ids("browser"), [made.id.uuidString])
        access.setOffers(.browsers, false, in: access.plans[0])
        // The switch is heard on the main actor's next turn.
        for _ in 0..<100 where !handed.assignments(for: bot).ids("browser").isEmpty { await Task.yield() }
        XCTAssertEqual(handed.assignments(for: bot).ids("browser"), [], "Her bot's browser tool loses it")
        provider.idle = [BrowserIdleNotice(agentID: bot, tabIDs: [UUID()], note: "Close the tab you left open.")]
        let notices = await browsers.idleNotices()
        XCTAssertEqual(notices.count, 0, "Nor is it told about tabs it can no longer close")
        XCTAssertEqual(browsers.link(for: ada), [])
        XCTAssertEqual(browsers.assigned(to: bot, for: ada), [])
        do { _ = try await browsers.openSurface(browser: made.id, tab: UUID(), for: ada); XCTFail("Watched a browser her plan leaves out") }
        catch { XCTAssertEqual(error.localizedDescription, "Your plan does not include browsers.") }
        do { _ = try await browsers.create(BrowserDraft(name: "Another"), for: ada); XCTFail("Made a browser her plan leaves out") }
        catch { XCTAssertEqual(error.localizedDescription, "Your plan does not include browsers.") }
        XCTAssertThrowsError(try browsers.assign([made.id], to: bot, for: ada))
        access.setOffers(.browsers, true, in: access.plans[0])
        for _ in 0..<100 where handed.assignments(for: bot).ids("browser").isEmpty { await Task.yield() }
        XCTAssertEqual(handed.assignments(for: bot).ids("browser"), [made.id.uuidString])
        XCTAssertEqual(browsers.assigned(to: bot, for: ada), [made.id], "Back, as it was")
        let back = await browsers.idleNotices()
        XCTAssertEqual(back.map(\.agentID), [bot])
        provider.idle = []
        XCTAssertEqual(browsers.browsers(for: ada).map(\.id), [made.id], "Her browser waited for her")

        try await browsers.delete(made.id, for: ada)
        XCTAssertEqual(browsers.assigned(to: bot, for: ada), [])
        XCTAssertEqual(browsers.browsers(for: ada), [])
    }
}
