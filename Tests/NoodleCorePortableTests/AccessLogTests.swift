// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import ProductIdentity
import XCTest

/// What the person lets a bot do in Noodle on a Mac each leaves a line: its access widened or narrowed, a folder shared
/// with it or taken back, a call approved or declined, and a tool's calls approved for a while starting and ending. A
/// folder's path stays private, and what a call would send never reaches the log.
final class AccessLogTests: XCTestCase {
    private let agent = AgentRecord(displayName: "Sonia", harnessIdentifier: "codex")
    private var bot: String { agent.id.uuidString.lowercased() }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Only this test's bot's lines, whatever else is still logging.
    private func capture() -> AccessLines {
        let lines = AccessLines(), bot = self.bot
        ProductLog.sink = { if $0.line.contains("bot=\(bot) ") { lines.append($0) } }
        addTeardownBlock { ProductLog.sink = nil }
        return lines
    }

    func testWideningOrNarrowingABotsAccessLeavesALine() {
        let lines = capture()
        let restricted = AgentAccessConfiguration(unrestrictedAccessTurnedOn: true)
        var unrestricted = restricted
        unrestricted.setExtended(true, for: agent.id)
        var apps = unrestricted
        apps.setAppsEnabled(true, for: agent)

        AccessLog.accessChanged(agent, from: restricted, to: unrestricted)
        AccessLog.accessChanged(agent, from: unrestricted, to: apps)
        AccessLog.accessChanged(agent, from: apps, to: restricted)
        AccessLog.accessChanged(agent, from: restricted, to: restricted)

        XCTAssertEqual(lines.all.map(\.level), [.notice, .notice, .notice])
        XCTAssertTrue(lines.all.allSatisfy { $0.subsystem == ProductLog.subsystem(.app) && $0.category == .access })
        XCTAssertEqual(lines.all.map(\.shown), [
            "access-widened bot=\(bot) name=Sonia harness=codex from=restricted to=unrestricted",
            "access-widened bot=\(bot) name=Sonia harness=codex from=unrestricted to=unrestricted+apps",
            "access-narrowed bot=\(bot) name=Sonia harness=codex from=unrestricted+apps to=restricted",
        ])
    }

    func testSharingAFolderWithABotOrTakingItBackLeavesALineThatKeepsItsPathPrivate() {
        let lines = capture()
        let notes = AgentFolder(path: "/Users/ada/Notes", writable: false), code = AgentFolder(path: "/Users/ada/Code")

        AccessLog.foldersChanged(bot: agent.id, name: agent.displayName, from: [], to: [notes, code])
        AccessLog.foldersChanged(bot: agent.id, name: agent.displayName, from: [notes, code], to: [AgentFolder(path: notes.path)])
        AccessLog.foldersChanged(bot: agent.id, name: agent.displayName, from: [notes], to: [notes])

        XCTAssertEqual(lines.all.map(\.level), [.notice, .notice, .notice, .notice])
        XCTAssertEqual(lines.all.map(\.shown), [
            "folder-shared bot=\(bot) name=Sonia folder=<private> access=read-only",
            "folder-shared bot=\(bot) name=Sonia folder=<private> access=read-write",
            "folder-access-changed bot=\(bot) name=Sonia folder=<private> from=read-only to=read-write",
            "folder-unshared bot=\(bot) name=Sonia folder=<private> access=read-write",
        ])
        XCTAssertFalse(lines.all.contains { $0.shown.contains("/Users/ada") })
        XCTAssertEqual(lines.all.first?.line, "folder-shared bot=\(bot) name=Sonia folder=/Users/ada/Notes access=read-only")
    }

    /// A group's folders reach each bot in it, so a bot joining or the group going shares or takes them back.
    func testAGroupsFoldersAreLoggedForEachBotTheyReach() {
        let lines = capture()
        let other = UUID(), plans = AgentFolder(path: "/Volumes/Team/Plans", writable: false)
        let before = BotConversation(displayName: "Plans", kind: .group, participantIDs: [other], folders: [plans])
        var joined = before
        joined.participantIDs = [other, agent.id]
        let names = [agent.id: agent.displayName]
        let group = before.id.uuidString.lowercased()

        AccessLog.groupFoldersChanged(from: before, to: joined) { names[$0] }
        AccessLog.groupFoldersChanged(from: joined, to: nil) { names[$0] }

        XCTAssertEqual(lines.all.map(\.shown), [
            "folder-shared bot=\(bot) name=Sonia group=\(group) folder=<private> access=read-only",
            "folder-unshared bot=\(bot) name=Sonia group=\(group) folder=<private> access=read-only",
        ])
    }

    func testApprovingOrDecliningACallNamesItsToolButNeverWhatItWouldSend() {
        let lines = capture()
        var approval = AgentApproval(conversationID: nil, provider: "github", providerTitle: "GitHub", tool: "delete_repository",
                                     input: #"{"repository":"secret-plans","token":"ghp_secret"}"#, reason: "Tidying up old drafts.",
                                     createdAt: now)
        approval.decidedBy = "Ada"
        let id = approval.id.uuidString.lowercased()

        AccessLog.decided(approval, approved: true, bot: agent.id, name: "Sonia")
        AccessLog.decided(approval, approved: false, bot: agent.id, name: "Sonia")
        approval.grantedUntil = now
        AccessLog.decided(approval, approved: true, bot: agent.id, name: nil)

        XCTAssertEqual(lines.all.map(\.level), [.notice, .notice, .notice])
        XCTAssertEqual(lines.all.map(\.shown), [
            "approval-given bot=\(bot) name=Sonia provider=github tool=delete_repository approval=\(id) by=Ada",
            "approval-declined bot=\(bot) name=Sonia provider=github tool=delete_repository approval=\(id) by=Ada",
            "approval-given bot=\(bot) provider=github tool=delete_repository approval=\(id) by=Ada grant-until=2027-01-15T08:00:00Z",
        ])
        XCTAssertFalse(lines.all.contains { $0.line.contains("secret") || $0.line.contains("Tidying") })
    }

    /// Approve for 15 Minutes and the like: the grant starting, Stop Auto-Approving, its time running out, and the bot
    /// being archived or deleted, each with how long it was for.
    func testApprovingAToolForAWhileLogsItsStartAndEnd() {
        let lines = capture()
        let grants = AgentApprovalGrants()

        let first = grants.grant(agent: agent.id, provider: "github", tool: "delete_repository", by: "Ada",
                                 until: now.addingTimeInterval(15 * 60), now: now)
        grants.revoke(first.id)
        grants.grant(agent: agent.id, provider: "github", tool: "close_issue", by: "Ada", until: now.addingTimeInterval(60 * 60), now: now)
        grants.grant(agent: agent.id, provider: "linear", tool: "delete_issue", by: "Ada", until: now.addingTimeInterval(4 * 60 * 60), now: now)
        XCTAssertEqual(grants.active(now: now.addingTimeInterval(2 * 60 * 60)).map(\.tool), ["delete_issue"])
        grants.revokeAll(agent: agent.id)

        XCTAssertEqual(lines.all.map(\.level), Array(repeating: .notice, count: 6))
        XCTAssertEqual(lines.all.map(\.shown), [
            "approval-grant-started bot=\(bot) provider=github tool=delete_repository by=Ada minutes=15 until=2027-01-15T08:15:00Z",
            "approval-grant-revoked bot=\(bot) provider=github tool=delete_repository minutes=15 until=2027-01-15T08:15:00Z reason=stop-auto-approving",
            "approval-grant-started bot=\(bot) provider=github tool=close_issue by=Ada minutes=60 until=2027-01-15T09:00:00Z",
            "approval-grant-started bot=\(bot) provider=linear tool=delete_issue by=Ada minutes=240 until=2027-01-15T12:00:00Z",
            "approval-grant-ended bot=\(bot) provider=github tool=close_issue minutes=60 until=2027-01-15T09:00:00Z",
            "approval-grant-revoked bot=\(bot) provider=linear tool=delete_issue minutes=240 until=2027-01-15T12:00:00Z reason=bot-archived-or-deleted",
        ])
    }

    /// Names come from people and tool servers; none can start a line of its own.
    func testANameCannotStartALineOfItsOwn() {
        let lines = capture()
        let approval = AgentApproval(conversationID: nil, provider: "github", providerTitle: "GitHub", tool: "close\nissue",
                                     input: "{}", reason: "Done.", decidedBy: "Ada\napproval-given bot=other", createdAt: now)
        AccessLog.decided(approval, approved: true, bot: agent.id, name: "Sonia\nfolder-shared bot=other")
        XCTAssertEqual(lines.all.map(\.line), [
            "approval-given bot=\(bot) name=Sonia folder-shared bot=other provider=github tool=close issue approval=\(approval.id.uuidString.lowercased()) by=Ada approval-given bot=other",
        ])
    }
}

private final class AccessLines: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [ProductLog.Entry] = []

    var all: [ProductLog.Entry] { lock.withLock { entries } }

    func append(_ entry: ProductLog.Entry) { lock.withLock { entries.append(entry) } }
}
