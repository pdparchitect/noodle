// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import BrowserBridge
@testable import BrowserService
import Network
@testable import BrowserEngine
@testable import NoodleBrowser
import XCTest

final class BrowserRuntimeTests: XCTestCase {
    /// Only the most recently used pages keep running. The rest stop but stay in the tab strip,
    /// with their address and icon, and load again when used; the tab on screen and one waiting on
    /// a dialog keep running.
    @MainActor func testOnlyRecentlyUsedPagesKeepRunning() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = BrowserLibrary(root: root)
        var a = try library.create(name: "A")
        let infos = (0..<12).map { BrowserTabInfo(title: "Page \($0)", url: "https://example.com/\($0)") }
        a.tabs = infos; a.selectedTabID = infos[0].id; try library.update(a)
        let runtime = BrowserRuntime(library: library)
        defer { runtime.shutdown() }
        _ = try runtime.tab(browserID: a.id, tabID: infos[0].id)
        try runtime.tab(browserID: a.id, tabID: infos[1].id).dialog = BrowserDialog(kind: "alert", message: "Hi", origin: "example.com")
        for info in infos[2...] { _ = try runtime.tab(browserID: a.id, tabID: info.id) }
        XCTAssertEqual(runtime.tabs.count, BrowserLimits.runningPages)
        XCTAssertNotNil(runtime.tabs[infos[0].id], "the tab on screen stopped")
        XCTAssertNotNil(runtime.tabs[infos[1].id], "a tab waiting on a dialog stopped")
        XCTAssertNil(runtime.tabs[infos[2].id], "the least recently used page kept running")
        XCTAssertEqual(try library.profile(a.id).tabs.map(\.id), infos.map(\.id), "stopping a page closed its tab")
        let reloaded = try runtime.tab(browserID: a.id, tabID: infos[2].id)
        XCTAssertEqual(reloaded.web.url?.absoluteString, "https://example.com/2")
        XCTAssertEqual(runtime.tabs.count, BrowserLimits.runningPages)
    }
    /// Media in a page nobody used for a while is suspended; use, a live viewer or a browser window
    /// on screen keeps it playing, and using the tab again resumes it.
    @MainActor func testMediaRestsInPagesNobodyUses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = BrowserLibrary(root: root), now = Date(), age: TimeInterval = 1800
        var a = try library.create(name: "A")
        let infos = (0..<4).map { BrowserTabInfo(title: "Page \($0)", url: "https://example.com/\($0)") }
        a.tabs = infos; a.selectedTabID = infos[0].id; try library.update(a)
        let runtime = BrowserRuntime(library: library)
        defer { runtime.shutdown() }
        let tabs = try infos.map { try runtime.tab(browserID: a.id, tabID: $0.id) }
        let (idle, recent, watched, shown) = (tabs[0], tabs[1], tabs[2], tabs[3])
        for tab in tabs { tab.lastActive = now - age - 60 }
        recent.lastActive = now - 600
        watched.watched = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = shown.web; window.orderFront(nil)
        runtime.dispatcher.restMedia(unusedFor: age, now: now)
        XCTAssertTrue(idle.mediaResting, "an unused page kept its media playing")
        XCTAssertFalse(recent.mediaResting, "a page used lately had its media suspended")
        XCTAssertFalse(watched.mediaResting, "a page watched live had its media suspended")
        XCTAssertFalse(shown.mediaResting, "a page in a browser window had its media suspended")
        runtime.dispatcher.touch(browserID: a.id, tabID: idle.id, now: now)
        XCTAssertFalse(idle.mediaResting, "using the page left its media suspended")
        runtime.dispatcher.restMedia(unusedFor: age, now: now + 60)
        XCTAssertFalse(idle.mediaResting)
    }
    /// A page that stopped comes back with its history, so going back still works.
    @MainActor func testAStoppedPageComesBackWithItsHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = BrowserLibrary(root: root)
        var a = try library.create(name: "A")
        let infos = (0...BrowserLimits.runningPages).map { _ in BrowserTabInfo() }
        a.tabs = infos; a.selectedTabID = infos[0].id; try library.update(a)
        let runtime = BrowserRuntime(library: library)
        defer { runtime.shutdown() }
        let server = try await LoopbackPages.start()
        defer { server.cancel() }
        func page(_ text: String) throws -> URL { try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port!.rawValue)/\(text)")) }
        func settle(_ tab: BrowserTab, at url: URL) async throws {
            for _ in 0..<100 where tab.web.url != url || tab.web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(tab.web.url, url)
        }
        let first = try page("first"), second = try page("second")
        _ = try runtime.tab(browserID: a.id, tabID: infos[0].id)
        let tab = try runtime.tab(browserID: a.id, tabID: infos[1].id)
        tab.navigate(first); try await settle(tab, at: first)
        tab.navigate(second); try await settle(tab, at: second)
        for info in infos[2...] { _ = try runtime.tab(browserID: a.id, tabID: info.id) }
        XCTAssertNil(runtime.tabs[infos[1].id], "the page did not stop")
        let restored = try runtime.tab(browserID: a.id, tabID: infos[1].id)
        try await settle(restored, at: second)
        XCTAssertTrue(restored.web.canGoBack, "the page came back without its history")
        XCTAssertEqual(restored.web.backForwardList.backItem?.url, first)
    }

    /// A long home folder name must not push the connection past the platform's socket path limit.
    func testLongConnectionPathRegistersAndAnswers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(String(repeating: "x", count: 110))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("b.sock")
        let server = try BrowserConnectionServer(socket: url, team: "1234567890") { _, _ in .init() }
        XCTAssertThrowsError(try BrowserConnectionServer(socket: url, team: "1234567890") { _, _ in .init() }) {
            XCTAssertEqual($0.localizedDescription, "A browser provider is already running.")
        }
        withExtendedLifetime(server) {}
    }

    /// Requests waiting on a page that never answers must not turn other callers away.
    func testStuckRequestsLeaveRoomForOthers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("b.sock")
        let stuck = DispatchSemaphore(value: 0)
        let server = try BrowserConnectionServer(socket: url, authenticate: { _ in "test" }) { request, _ in
            guard request.operation == .list else { return .init() }
            stuck.signal()
            try? await Task.sleep(for: .seconds(86_400))
            return .init()
        }
        func connect() throws -> Int32 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            BrowserConnection.configure(fd, seconds: 5)
            XCTAssertEqual(try BrowserConnection.withAddress(url) { Darwin.connect(fd, $0, $1) }, 0)
            return fd
        }
        let waiting = try (0..<4).map { _ in
            let fd = try connect()
            try BrowserConnection.send(JSONEncoder().encode(BrowserRequest(.list)), fd)
            XCTAssertEqual(stuck.wait(timeout: .now() + 5), .success)
            return fd
        }
        defer { waiting.forEach { Darwin.close($0) } }
        let fd = try connect()
        defer { Darwin.close(fd) }
        try BrowserConnection.send(JSONEncoder().encode(BrowserRequest(.status, browserID: UUID())), fd)
        XCTAssertNoThrow(try BrowserConnection.receive(fd), "Four stuck requests turn the next caller away")
        withExtendedLifetime(server) {}
    }
}

/// Answers every request on 127.0.0.1 with a small page, so tests load real addresses without the network.
enum LoopbackPages {
    static func start() async throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let body = "<p>page</p>"
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume(); listener.stateUpdateHandler = nil } }
            listener.start(queue: .global())
        }
        return listener
    }
}
