// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import XCTest

/// A bot's activity on a phone or in a terminal, as its Hub sends it while the screen shows it.
@MainActor final class HubBotActivityTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func line(_ id: UUID, _ title: String, _ detail: String = "") -> HubActivityLine {
        HubActivityLine(id: id, date: date, title: title, detail: detail)
    }

    func testAGrownLineReplacesItsCopyAndANewOneComesLast() {
        let (reply, tool, done) = (UUID(), UUID(), UUID())
        let activity = HubBotActivity()

        activity.take(LinkActivity(lines: [line(reply, "Reply", "Good "), line(tool, "Read file")], revision: 2))
        activity.take(LinkActivity(lines: [line(reply, "Reply", "Good evening."), line(done, "Done")], revision: 4))

        XCTAssertEqual(activity.lines.map(\.id), [reply, tool, done])
        XCTAssertEqual(activity.lines.first?.detail, "Good evening.")
        XCTAssertEqual(activity.revision, 4)
    }

    func testHeaderReplacesThePreviousOneEvenWithoutLinesOrOnAnOlderHub() throws {
        let log = HubBotActivity()
        let away = LinkActivity(lines: [], revision: 3, activityTitle: "Codex · Small · Work (temporary)",
                                modelID: "small", fallbackLogin: "Codex · Work")
        log.take(try XCTUnwrap(LinkActivity(frame: away.frame)))
        XCTAssertEqual(log.activityTitle, away.activityTitle)
        XCTAssertEqual(log.modelID, "small")
        XCTAssertEqual(log.fallbackLogin, "Codex · Work")
        struct Old: Decodable { let lines: [HubActivityLine]; let revision: Int }
        XCTAssertEqual(try JSONDecoder().decode(Old.self, from: away.frame).revision, 3)
        log.take(LinkActivity(lines: [], revision: 4, activityTitle: "Claude Code"))
        XCTAssertEqual(log.activityTitle, "Claude Code")
        XCTAssertNil(log.modelID)
        XCTAssertNil(log.fallbackLogin)
        log.take(try XCTUnwrap(LinkActivity(frame: Data(#"{"lines":[],"revision":5}"#.utf8))))
        XCTAssertNil(log.activityTitle)
        XCTAssertNil(log.fallbackLogin)
        XCTAssertEqual(log.revision, 5)
    }

    func testOnlyTheLatestLinesAreKept() {
        let ids = (0..<5).map { _ in UUID() }
        let activity = HubBotActivity(limit: 3)

        activity.take(LinkActivity(lines: ids.prefix(4).map { line($0, "Step") }, revision: 4))
        XCTAssertEqual(activity.lines.map(\.id), Array(ids[1..<4]))
        activity.take(LinkActivity(lines: [line(ids[4], "Step")], revision: 5))
        XCTAssertEqual(activity.lines.map(\.id), Array(ids[2..<5]))
    }

    /// Clear empties only the screen: following goes on from where it was, so only new lines come.
    func testClearEmptiesTheScreenAndKeepsTheRevision() {
        let activity = HubBotActivity()
        activity.take(LinkActivity(lines: [line(UUID(), "Reply", "Hi")], revision: 3))

        activity.clear()
        XCTAssertTrue(activity.lines.isEmpty)
        XCTAssertEqual(activity.revision, 3)
        let next = UUID()
        activity.take(LinkActivity(lines: [line(next, "Done")], revision: 4))
        XCTAssertEqual(activity.lines.map(\.id), [next])
    }

    /// Copy and Copy All copy what the Mac's activity window does: the time and title, then any output under it.
    func testALineCopiesAsTheMacCopiesIt() {
        let time = date.formatted(.dateTime.hour().minute().second())
        let activity = HubBotActivity()
        activity.take(LinkActivity(lines: [line(UUID(), "Reply", "Good evening.\n"), line(UUID(), "Done")], revision: 2))

        XCTAssertEqual(activity.lines[0].text, "[\(time)] Reply\nGood evening.\n")
        XCTAssertEqual(activity.text, "[\(time)] Reply\nGood evening.\n[\(time)] Done\n")
    }

    /// Show Activity is offered only for the person's own bots, on a Hub that says it shows activity.
    func testActivityShowsOnlyForYourOwnBotsOnAHubThatShowsIt() {
        let draft = LinkBotDraft(name: "Scout", provider: "claude")
        let own = LinkBot(id: UUID(), conversationID: UUID(), draft: draft, createdAt: date)
        let shared = LinkBot(id: UUID(), conversationID: UUID(), draft: draft, createdAt: date, owner: "Ada")
        let shows = LinkStatus(hubName: "Hub", userName: "Petko", planName: "Default", harnesses: [], endpoints: [], showsActivity: true)
        let older = LinkStatus(hubName: "Hub", userName: "Petko", planName: "Default", harnesses: [], endpoints: [])

        XCTAssertTrue(own.showsActivity(on: shows))
        XCTAssertFalse(shared.showsActivity(on: shows))
        XCTAssertFalse(own.showsActivity(on: older))
        XCTAssertFalse(own.showsActivity(on: nil))
    }

    /// Following opens the channel from the revision the screen has, opens it again from the last frame's after it
    /// drops, and closes it once cancelled, as when the screen goes or the app leaves the front.
    func testFollowingReopensFromTheLastRevisionAndClosesWhenCancelled() async {
        final class Channels {
            var asked: [Int?] = []
            var closed = 0
        }
        let channels = Channels(), activity = HubBotActivity()
        let (reply, done) = (UUID(), UUID())
        let (reopened, signal) = AsyncStream<Void>.makeStream()

        let following = Task { @MainActor in
            await HubPairing.followActivity(after: 7, retry: .zero, take: { frame in
                activity.take(frame)
                if frame.revision == 9 { signal.yield() }
            }, open: { after in
                channels.asked.append(after)
                let (frames, channel) = AsyncThrowingStream<Data, Error>.makeStream()
                if channels.asked.count == 1 {
                    channel.yield(LinkActivity(lines: [self.line(reply, "Reply", "Good ")], revision: 8).frame)
                    // A keep-alive or anything else that is not activity is passed over.
                    channel.yield(Data("{}".utf8))
                    channel.finish(throwing: URLError(.networkConnectionLost))
                } else {
                    channel.yield(LinkActivity(lines: [self.line(reply, "Reply", "Good evening."), self.line(done, "Done")], revision: 9).frame)
                }
                return (frames, { channels.closed += 1 })
            })
        }
        for await _ in reopened { break }
        following.cancel()
        await following.value

        XCTAssertEqual(channels.asked, [7, 8])
        XCTAssertEqual(channels.closed, 2)
        XCTAssertEqual(activity.lines.map(\.id), [reply, done])
        XCTAssertEqual(activity.lines.first?.detail, "Good evening.")
        XCTAssertEqual(activity.revision, 9)
    }
}
