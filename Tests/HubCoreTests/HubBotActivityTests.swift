// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubLink
import HubMac
import NoodleCore
import NoodleRuntime
import XCTest

/// A Hub bot's owner sees its activity on their devices, as Show Activity shows a bot that runs on the Mac; nobody it
/// is shared with does.
@MainActor final class HubBotActivityTests: XCTestCase {
    private struct Fixture {
        let hub: Hub
        let log: ActivityLog
        let ada: HubUser
        let grace: HubUser
        let kai: AgentRecord
        /// Ada's device and Grace's, paired with the Hub.
        let adas: LinkPublicKey
        let graces: LinkPublicKey
    }

    private func fixture() throws -> Fixture {
        let (runtime, _) = try fakeRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-bot-activity-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root, messenger: nil, runtime: runtime)
        try hub.repository.prepare()
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let ada = try hub.access.addUser(named: "Ada"), grace = try hub.access.addUser(named: "Grace")
        hub.access.move(ada, to: plan)
        hub.access.move(grace, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: ada)
        _ = try hub.bots.share(bot.id, with: [grace.id], for: ada)
        let kai = try XCTUnwrap(hub.repository.loadAgents().first { $0.id == bot.id })
        let adas = LinkIdentity().publicKey, graces = LinkIdentity().publicKey
        hub.access.addDevice(named: "Mac", key: adas, for: ada, at: Date())
        hub.access.addDevice(named: "iPhone", key: graces, for: grace, at: Date())
        return Fixture(hub: hub, log: runtime.activity.log(for: kai.id), ada: ada, grace: grace, kai: kai, adas: adas, graces: graces)
    }

    private func ask(_ request: LinkRequest, from key: LinkPublicKey, _ f: Fixture) async throws -> LinkResponse {
        guard case .response(let data) = await f.hub.link.reply(to: try LinkProtocol.encode(request), from: key) else {
            throw XCTSkip("The Hub opened a stream")
        }
        return try LinkProtocol.decodeResponse(data)
    }

    func testItsOwnerReadsItsActivityAndSomeoneItIsSharedWithIsRefused() async throws {
        let f = try fixture()
        f.log.record(.init(title: "Reading files"))
        f.log.record(.init(title: "Running command", detail: "swift test"))

        let mine = try f.hub.bots.activity(of: f.kai.id, after: nil, for: f.ada)
        XCTAssertEqual(mine.lines.suffix(2).map(\.title), ["Reading files", "Running command"])
        XCTAssertEqual(mine.lines.suffix(2).map(\.detail), ["", "swift test"])
        XCTAssertEqual(mine.lines.map(\.id), f.log.entries.map(\.id))
        XCTAssertEqual(mine.revision, f.log.revision)
        XCTAssertThrowsError(try f.hub.bots.activity(of: f.kai.id, after: nil, for: f.grace), "Only its owner sees what it does")

        let query = LinkActivityQuery(botID: f.kai.id)
        guard case .activity(let answered) = try await ask(.activity(query), from: f.adas, f) else { return XCTFail("No activity") }
        // Times travel as seconds, so they come back rounded.
        XCTAssertEqual(answered.lines.map(\.id), mine.lines.map(\.id))
        XCTAssertEqual(answered.lines.map(\.detail), mine.lines.map(\.detail))
        XCTAssertEqual(answered.revision, mine.revision)
        guard case .failure = try await ask(.activity(query), from: f.graces, f) else {
            return XCTFail("Someone the bot is shared with read its activity")
        }
        guard case .response(let refused) = await f.hub.link.reply(to: try LinkProtocol.encode(.watchActivity(query)), from: f.graces),
              case .failure = try LinkProtocol.decodeResponse(refused) else {
            return XCTFail("Someone the bot is shared with watched its activity")
        }
    }

    func testOnlyLinesNewSinceARevisionComeBack() throws {
        let f = try fixture()
        f.log.record(.init(title: "Reading files"))
        let seen = try f.hub.bots.activity(of: f.kai.id, after: nil, for: f.ada)
        f.log.record(.init(title: "Writing a reply"))

        let next = try f.hub.bots.activity(of: f.kai.id, after: seen.revision, for: f.ada)
        XCTAssertEqual(next.lines.map(\.title), ["Writing a reply"])
        XCTAssertGreaterThan(next.revision, seen.revision)
        XCTAssertEqual(try f.hub.bots.activity(of: f.kai.id, after: next.revision, for: f.ada).lines, [], "Nothing new since")
        // A revision from before the Hub started again is ahead of its log, which is all new to the device.
        XCTAssertEqual(try f.hub.bots.activity(of: f.kai.id, after: next.revision + 100, for: f.ada).lines.suffix(2).map(\.title),
                       ["Reading files", "Writing a reply"])
    }

    func testALineThatGrowsAsItStreamsComesThroughWhole() throws {
        let f = try fixture()
        f.log.record(.init(title: "Reply", detail: "Good ", streamID: "reply", appending: true))
        let seen = try f.hub.bots.activity(of: f.kai.id, after: nil, for: f.ada)
        f.log.record(.init(title: "Reply", detail: "evening.", streamID: "reply", appending: true))

        let grown = try f.hub.bots.activity(of: f.kai.id, after: seen.revision, for: f.ada)
        XCTAssertEqual(grown.lines.map(\.id), seen.lines.map(\.id), "The same line, not a new one")
        XCTAssertEqual(grown.lines.map(\.detail), ["Good evening."])
    }

    /// While the window is open the Hub says what changed, a line growing included, and stops once it closes.
    func testWatchingSendsWhatChangesUntilTheWindowCloses() async throws {
        let f = try fixture()
        f.log.record(.init(title: "Reading files"))
        let reply = await f.hub.link.reply(to: try LinkProtocol.encode(.watchActivity(LinkActivityQuery(botID: f.kai.id))), from: f.adas)
        guard case .stream(let open) = reply else { return XCTFail("Watching opens a stream") }
        let window = WatchingStream(peer: f.adas)
        open(window)
        try await waitFor { window.activities.count == 1 }
        XCTAssertEqual(window.activities.first?.lines.last?.title, "Reading files", "What the Hub has comes first")

        f.log.record(.init(title: "Reply", detail: "Good ", streamID: "reply", appending: true))
        try await waitFor { window.activities.last?.lines.map(\.detail) == ["Good "] }
        f.log.record(.init(title: "Reply", detail: "evening.", streamID: "reply", appending: true))
        try await waitFor { window.activities.last?.lines.map(\.detail) == ["Good evening."] }
        XCTAssertEqual(Set(window.activities.dropFirst().flatMap(\.lines).map(\.id)).count, 1, "Only the line that changed")

        window.close()
        let sent = window.frames
        f.log.record(.init(title: "Done"))
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(window.frames, sent, "Nothing goes down a closed window")
    }

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out", file: file, line: line)
    }
}

/// A device's activity window as the Hub sees it: everything sent down it, after it closed too.
private final class WatchingStream: LinkServerStream, @unchecked Sendable {
    let peer: LinkPublicKey
    private let lock = NSLock()
    private var sent: [Data] = []
    private var closed = false
    private var closing: [@Sendable () -> Void] = []

    init(peer: LinkPublicKey) { self.peer = peer }

    var isClosed: Bool { lock.withLock { closed } }
    var pendingBytes: Int { 0 }
    var frames: Int { lock.withLock { sent.count } }
    var activities: [LinkActivity] { lock.withLock { sent }.compactMap(LinkActivity.init(frame:)) }

    func onFrame(_ handler: @escaping @Sendable (Data) -> Void) {}
    func onClose(_ handler: @escaping @Sendable () -> Void) { lock.withLock { closing.append(handler) } }
    func send(_ payload: Data) { lock.withLock { sent.append(payload) } }
    func close() {
        let handlers = lock.withLock { () -> [@Sendable () -> Void] in
            guard !closed else { return [] }
            closed = true
            return closing
        }
        handlers.forEach { $0() }
    }
}
