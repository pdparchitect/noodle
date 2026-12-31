// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Synchronization
@testable import HubClient
import XCTest

/// What a person does with their bots, groups, files and Hubs, against the same loopback Hub.
extension ChatsTests {
    private func loadedThread() async throws -> (HubChats, HubThread) {
        let chats = try await joinedChats()
        try await chats.reload()
        return (chats, try XCTUnwrap(chats.listedThreads.first))
    }

    func testPinningAsksTheHubAndPutsTheConversationFirst() async throws {
        let (chats, thread) = try await loadedThread()

        try await chats.setPinned(true, thread)

        XCTAssertNotNil(chats.thread(thread.id)?.pinnedAt)
        XCTAssertTrue(hub.requests.contains(.pin(LinkPin(conversationID: hub.conversationID, pinned: true))))
    }

    func testAPinTheHubRefusesGoesBack() async throws {
        let (chats, thread) = try await loadedThread()
        hub.answering = { request in if case .pin = request { .failure("No pins here.") } else { nil } }

        do {
            try await chats.setPinned(true, thread)
            XCTFail("The Hub refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "No pins here.")
        }
        XCTAssertNil(chats.thread(thread.id)?.pinnedAt)
    }

    func testArchivingTakesTheBotOffTheListUntilBroughtBack() async throws {
        let (chats, thread) = try await loadedThread()

        try await chats.setArchived(true, thread)

        XCTAssertEqual(chats.listedThreads, [])
        XCTAssertEqual(chats.archivedThreads.map(\.id), [thread.id])
        try await chats.setArchived(false, try XCTUnwrap(chats.archivedThreads.first))
        XCTAssertEqual(chats.listedThreads.map(\.id), [thread.id])
    }

    func testAKickTheHubQuestionsIsConfirmedWithItsAnswer() async throws {
        let (chats, thread) = try await loadedThread()
        let confirmation = LinkKickConfirmation(id: UUID(), title: "Recover Blake?", message: "It was interrupted.",
                                                confirmTitle: "Recover", offersNewSession: true)
        hub.answering = { request in if case .kick = request { .kickConfirmation(confirmation) } else { nil } }
        let bot = try XCTUnwrap(thread.bot)

        let asked = try await chats.kick(bot)
        XCTAssertEqual(asked, confirmation)
        try await chats.confirmKick(confirmation, for: bot)

        XCTAssertTrue(hub.requests.contains(.confirmKick(botID: bot.id, confirmationID: confirmation.id)))
    }

    func testANewBotIsListedAndIntroducesItself() async throws {
        let (chats, _) = try await loadedThread()
        let made = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Oscar", provider: "codex"), createdAt: Date())
        hub.answering = { request in if case .createBot = request { .bot(made) } else { nil } }

        try await chats.create(LinkBotDraft(name: "Oscar", provider: "codex"))

        XCTAssertEqual(chats.bots.map(\.draft.name), ["Blake", "Oscar"])
        XCTAssertTrue(hub.requests.contains(.introduce(conversationID: made.conversationID)))
    }

    func testADeletedBotLeavesWithItsConversation() async throws {
        hub.messages = [hub.reply("Hi", at: Date(timeIntervalSince1970: 1))]
        let (chats, thread) = try await loadedThread()

        try await chats.delete(try XCTUnwrap(thread.bot))

        XCTAssertEqual(chats.bots, [])
        XCTAssertNil(chats.conversations[hub.conversationID])
    }

    /// A bot one of the person's devices runs in a group, such as one on their Mac, speaks under its own name.
    func testABotADeviceRunsInAGroupSpeaksUnderItsOwnName() async throws {
        let theo = LinkHostedMember(id: UUID(), draft: LinkBotDraft(name: "Theo", provider: "codex"), available: true, deviceName: "Mac")
        var group = LinkGroup(id: UUID(), draft: LinkGroupDraft(name: "Noodle Dev", botIDs: [hub.botID]), createdAt: Date())
        group.hostedMembers = [theo]
        let listed = group
        hub.answering = { request in if case .groups = request { .groups([listed]) } else { nil } }
        let (chats, _) = try await loadedThread()
        let thread = HubThread.group(try XCTUnwrap(chats.groups.first))
        let said = { (author: UUID) in
            LinkMessage(id: UUID(), conversationID: group.id, author: .bot(author), body: "Hi", createdAt: Date(), delivered: true)
        }

        XCTAssertEqual(chats.authorName(of: said(theo.id), in: thread), "Theo")
        XCTAssertEqual(chats.authorName(of: said(hub.botID), in: thread), chats.bots.first?.draft.name)
        XCTAssertEqual(chats.authorName(of: said(UUID()), in: thread), "Deleted bot", "Never the group's own name")
    }

    func testAGroupsNotificationsShowAtOnceAndGoBackWhenRefused() async throws {
        let group = LinkGroup(id: UUID(), draft: LinkGroupDraft(name: "Team", botIDs: [hub.botID]), createdAt: Date())
        hub.answering = { request in
            switch request {
            case .groups: .groups([group])
            case .setNotifications: .failure("Not now.")
            default: nil
            }
        }
        let (chats, _) = try await loadedThread()

        do {
            try await chats.setNotifications(.muted, of: group)
            XCTFail("The Hub refused")
        } catch {}

        XCTAssertNil(chats.chosenNotifications(of: group))
        XCTAssertTrue(hub.requests.contains(.setNotifications(LinkNotificationsChange(conversationID: group.id, notifications: .muted))))
    }

    func testPastedPictureAndDroppedFileStayWithTheTextThroughRetry() async throws {
        let (chats, thread) = try await loadedThread()
        chats.retryPauses = [.zero]
        hub.refuses = true
        let notes = directory.appendingPathComponent("notes.txt")
        try Data("Notes".utf8).write(to: notes)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        var image: HubDraftFile? = try HubDraftFile(png: png, in: directory)
        let url = try XCTUnwrap(image?.url)
        try await chats.send("Keep these", attachments: [try XCTUnwrap(image), HubDraftFile(notes)], to: thread)
        image = nil
        let waiting = try XCTUnwrap(chats.messages(of: thread).last)
        XCTAssertTrue(chats.canTryAgain(waiting))
        XCTAssertEqual(try Data(contentsOf: url), png)

        hub.refuses = false
        hub.files = [:]
        await chats.tryAgain(waiting)
        let sent = try XCTUnwrap(hub.messages.last)
        XCTAssertEqual(sent.body, "Keep these")
        XCTAssertEqual(sent.attachments.map(\.filename), ["Pasted Image.png", "notes.txt"])
        XCTAssertEqual(sent.attachments.compactMap { hub.files[$0.id]?.data }, [png, Data("Notes".utf8)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: notes), Data("Notes".utf8))
    }

    func testAFileGoesUpBeforeItsMessage() async throws {
        let (chats, thread) = try await loadedThread()
        let file = directory.appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("Remember the milk".utf8).write(to: file)

        try await chats.send("", files: [file], to: thread)

        let sent = try XCTUnwrap(chats.messages(of: thread).last)
        XCTAssertEqual(sent.body, "Sent 1 attachment")
        XCTAssertNil(chats.delivery(of: sent))
        XCTAssertEqual(sent.attachments.map(\.filename), ["notes.txt"])
        XCTAssertEqual(sent.attachments.first?.mediaType, "text/plain")
        XCTAssertEqual(hub.files.values.map { String(decoding: $0.data, as: UTF8.self) }, ["Remember the milk"])
    }

    func testADownloadedFileTakesAFreeName() async throws {
        let (chats, thread) = try await loadedThread()
        let attachment = LinkAttachment(id: UUID(), filename: "report.pdf", mediaType: "application/pdf", byteCount: 5)
        hub.files = [attachment.id: (attachment, Data("hello".utf8))]
        let message = LinkMessage(id: UUID(), conversationID: thread.conversationID, author: .bot(hub.botID), body: "",
                                  createdAt: Date(), delivered: true, attachments: [attachment])
        let folder = directory.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("report.pdf"))

        let saved = try await chats.download(attachment, of: message, into: folder, by: "Noodle Terminal")

        XCTAssertEqual(saved.lastPathComponent, "report 2.pdf")
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "hello")
    }

    func testAToolIsAssignedAlongsideTheOnesTheBotHas() async throws {
        let first = UUID(), second = UUID()
        let computers = Mutex([LinkComputer(id: first, name: "Studio", kind: "linux", state: "running", symbol: "desktopcomputer", colour: 0,
                                            botIDs: [hub.botID]),
                               LinkComputer(id: second, name: "Lab", kind: "linux", state: "stopped", symbol: "desktopcomputer", colour: 1)])
        let botID = hub.botID
        hub.answering = { request in
            switch request {
            case .computers: return .computers(computers.withLock { $0 })
            case .assignComputers(_, let ids):
                computers.withLock { list in
                    for index in list.indices {
                        list[index].botIDs = ids.contains(list[index].id) ? [botID] : []
                    }
                }
                return .done
            default: return nil
            }
        }
        let (chats, thread) = try await loadedThread()
        let bot = try XCTUnwrap(thread.bot)

        try await chats.setAssigned(true, .computer, second, for: bot)

        XCTAssertEqual(chats.tools(.computer, for: bot).map(\.assigned), [true, true])
        let assigned: [Set<UUID>] = hub.requests.compactMap { if case .assignComputers(_, let ids) = $0 { Set(ids) } else { nil } }
        XCTAssertEqual(assigned, [[first, second]])
    }

    func testSpacesShowEveryHubOrOne() async throws {
        let hubs = try await joined()
        let chats = try XCTUnwrap(hubs.chats.first)
        try await chats.reload()
        XCTAssertEqual(hubs.spaces, [.all, .hub(chats.id)])

        hubs.space = .hub(chats.id)
        XCTAssertEqual(hubs.rows.map(\.thread.name), ["Blake"])
        XCTAssertEqual(hubs.name(of: hubs.space), "Studio")

        hubs.leave(chats)

        XCTAssertEqual(hubs.space, .all)
        XCTAssertEqual(hubs.chats.count, 0)
        XCTAssertEqual(hubs.rows.count, 0)
    }
}

/// What Noodle for Windows takes from HubClient to stop bots, send at once and notify.
extension ChatsTests {
    func testStoppingABotAsksTheHub() async throws {
        let chats = try await joinedChats()
        try await chats.reload()
        let bot = try XCTUnwrap(chats.listedThreads.first?.bot)

        try await chats.stop(bot)

        XCTAssertTrue(hub.requests.contains(.stop(botID: bot.id)))
    }

    func testSendImmediatelyAsksTheHubToInterrupt() async throws {
        let chats = try await joinedChats()
        try await chats.reload()
        let thread = try XCTUnwrap(chats.listedThreads.first)

        try await chats.send("Now", to: thread, interrupt: true)
        try await chats.send("Later", to: thread)

        let sent = hub.requests.compactMap { request -> LinkOutgoingMessage? in if case .send(let message) = request { message } else { nil } }
        XCTAssertEqual(sent.map(\.interrupt), [true, nil])
    }

    func testOnlyRepliesArrivingLiveAreAnnounced() async throws {
        hub.messages = [hub.reply("Before", at: Date(timeIntervalSince1970: 10))]
        let chats = try await joinedChats()
        var arrived: [String] = []
        chats.onArrival = { arrived.append($0.body) }
        try await chats.reload()
        XCTAssertEqual(arrived, [], "What was there before is not new")

        hub.messages.append(hub.reply("Hello", at: Date()))
        try await chats.apply(.conversationChanged(conversationID: hub.conversationID, count: hub.messages.count))

        XCTAssertEqual(arrived, ["Hello"])
        let thread = try XCTUnwrap(chats.listedThreads.first)
        XCTAssertTrue(chats.notifies(try XCTUnwrap(chats.messages(of: thread).last), in: thread))
        XCTAssertFalse(chats.notifies(try XCTUnwrap(chats.messages(of: thread).first.map { var mine = $0; mine.author = .you; return mine }),
                                      in: thread))
    }

    func testAnAdminsNoticeArrivingLiveIsAnnouncedAndNotifiesEvenInAMutedConversation() async throws {
        let chats = try await joinedChats()
        var arrived: [String] = []
        chats.onArrival = { arrived.append($0.body) }
        try await chats.reload()

        hub.messages.append(LinkMessage(id: UUID(), conversationID: hub.conversationID, author: .system,
                                        body: "From this Hub's admin: Maintenance at noon", createdAt: Date(), delivered: true))
        try await chats.apply(.conversationChanged(conversationID: hub.conversationID, count: hub.messages.count))

        XCTAssertEqual(arrived, ["From this Hub's admin: Maintenance at noon"])
        let thread = try XCTUnwrap(chats.listedThreads.first)
        let notice = try XCTUnwrap(chats.messages(of: thread).last)
        XCTAssertTrue(chats.notifies(notice, in: thread))
        let mutedGroup = HubThread.group(LinkGroup(id: UUID(), draft: LinkGroupDraft(name: "Team", botIDs: []), createdAt: Date(),
                                                   notifications: .muted))
        XCTAssertTrue(chats.notifies(notice, in: mutedGroup), "A notice is addressed to the person")
    }

    func testAReplyReadOnAnotherDeviceWhileAwayIsNotAnnouncedOnReconnecting() async throws {
        let chats = try await joinedChats()
        var arrived: [String] = []
        chats.onArrival = { arrived.append($0.body) }
        try await chats.reload()

        // While this device slept, a reply came and was read on the phone.
        let reply = hub.reply("Done", at: Date())
        hub.messages.append(reply)
        hub.readUpTo = reply.createdAt
        try await chats.reload()

        XCTAssertEqual(arrived, [])
    }

    func testASuspendedBotSaysUntilWhen() {
        var bot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Blake", provider: "codex"), createdAt: Date(),
                          phase: .working, status: "Reading")
        XCTAssertEqual(bot.activity, "working… · Reading")
        XCTAssertTrue(bot.isWorking)
        bot.suspendedUntil = .distantFuture
        XCTAssertEqual(bot.activity, "Suspended")
    }
}

/// Joining a Hub that may run on this computer, as Noodle for Windows does.
extension ChatsTests {
    func testAHubReachedOverLoopbackKeepsIt() async throws {
        let hubs = HubList(directory: directory, deviceName: "Test PC")

        await hubs.joinTryingLoopback(hub.invitation.url().absoluteString)

        let pairing = try XCTUnwrap(hubs.chats.first?.pairing)
        XCTAssertEqual(pairing.hub?.deviceEndpoints, [LinkEndpoint(host: "127.0.0.1", port: hub.port)])
    }

    func testAHubReachedAnotherWayDropsLoopback() async throws {
        // Loopback takes the port of the invitation's first address, where nothing listens; the Hub answers on IPv6.
        var invitation = hub.invitation
        invitation.endpoints = [LinkEndpoint(host: "127.0.0.1", port: try await Self.closedPort()), LinkEndpoint(host: "::1", port: hub.port)]
        let hubs = HubList(directory: directory, deviceName: "Test PC")

        await hubs.joinTryingLoopback(invitation.url().absoluteString)

        let pairing = try XCTUnwrap(hubs.chats.first?.pairing)
        XCTAssertEqual(pairing.endpoint, LinkEndpoint(host: "::1", port: hub.port))
        XCTAssertEqual(pairing.hub?.deviceEndpoints, [])
    }

    /// A UDP port nothing listens on, from a Hub started and stopped again.
    private static func closedPort() async throws -> UInt16 {
        let other = FakeHub()
        try await other.start()
        defer { other.stop() }
        return other.port
    }

    func testTheReactionsOfferedAreSixDistinctEmoji() {
        XCTAssertEqual(HubChats.reactions.count, 6)
        XCTAssertEqual(Set(HubChats.reactions).count, 6)
        XCTAssertEqual(HubChats.reactions.first, "👍")
    }

    func testABotSaysWhyItIsPausedBeforeWhatItIsDoing() {
        let pause = LinkBotPause(summary: "Paused: plan limit")
        let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Blake", provider: "codex"), createdAt: Date(),
                          phase: .working, status: "Reading", pause: pause)
        XCTAssertEqual(bot.activity, "Paused: plan limit")
        XCTAssertFalse(bot.isWorking)
        XCTAssertNil(LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Blake", provider: "codex"), createdAt: Date()).activity)
    }
}

/// A bot's run, as Noodle for Windows manages it.
extension ChatsTests {
    func testSuspendingABotShowsUntilWhenAndUnsuspendingClearsIt() async throws {
        let chats = try await joinedChats()
        try await chats.reload()
        let bot = try XCTUnwrap(chats.listedThreads.first?.bot)
        let until = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded())

        try await chats.setSuspended(until: until, bot)
        XCTAssertEqual(chats.bots.first?.suspendedUntil, until)
        XCTAssertTrue(hub.requests.contains(.suspend(LinkSuspension(id: bot.id, until: until))))

        try await chats.setSuspended(until: nil, bot)
        XCTAssertNil(chats.bots.first?.suspendedUntil)
    }

    func testOnlyYourOwnWorkingBotCanBeStoppedOnAHubThatStopsBots() async throws {
        hub.answering = { request in
            guard case .status = request else { return nil }
            return .status(LinkStatus(hubName: "Studio", userName: "Ada", planName: "Default", harnesses: [], endpoints: [],
                                      stopsBots: true))
        }
        let chats = try await joinedChats()
        await chats.pairing.refresh()
        var bot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Blake", provider: "codex"), createdAt: Date(),
                          phase: .working)
        XCTAssertTrue(chats.canStop(bot))
        bot.owner = "Grace"
        XCTAssertFalse(chats.canStop(bot), "A bot shared with you is its owner's to stop")
        bot.owner = nil
        bot.phase = .ready
        XCTAssertFalse(chats.canStop(bot))
    }
}

@MainActor final class DownloadSaveTests: XCTestCase {
    func testUnknownMoveErrorRetriesOnlyAnOccupiedDestination() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("report.pdf")
        var attempted: [String] = []
        do {
            _ = try await HubChats.saveDownload(named: "report.pdf", into: folder, by: "Noodle Terminal", move: { _, destination in
                attempted.append(destination.lastPathComponent)
                if attempted.count > 2 { throw CocoaError(.fileNoSuchFile) }
                throw CocoaError(.fileWriteUnknown)
            }) { staging in
                try Data([1]).write(to: existing)
                try Data([2]).write(to: staging)
            }
            XCTFail("The second move failed on a free name")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteUnknown) }
        XCTAssertEqual(attempted, ["report.pdf", "report 2.pdf"])
        XCTAssertEqual(try Data(contentsOf: existing), Data([1]))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), ["report.pdf"])
    }

    func testAnInterruptedSaveLeavesBothTheExistingFileAndItsReplacementAlone() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = folder.appendingPathComponent("report.pdf")
        let next = folder.appendingPathComponent("report 2.pdf")
        try Data([1]).write(to: existing)
        do {
            _ = try await HubChats.saveDownload(named: "report.pdf", into: folder, by: "Noodle Terminal") { partial in
                try Data([2]).write(to: partial)
                XCTAssertFalse(FileManager.default.fileExists(atPath: next.path), "The incomplete download is already visible")
                try Data([3]).write(to: next, options: .atomic)
                throw CocoaError(.fileReadUnknown)
            }
            XCTFail("The transfer was interrupted")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileReadUnknown) }
        XCTAssertEqual(try Data(contentsOf: existing), Data([1]))
        XCTAssertEqual(try Data(contentsOf: next), Data([3]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["report 2.pdf", "report.pdf"])
    }

    func testASaveKeepsTheNameAnotherFileTookDuringItsDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wanted = folder.appendingPathComponent("report.pdf")
        let saved = try await HubChats.saveDownload(named: "report.pdf", into: folder, by: "Noodle Terminal") { partial in
            try Data([4]).write(to: partial)
            try Data([5]).write(to: wanted, options: .atomic)
        }
        XCTAssertEqual(saved.lastPathComponent, "report 2.pdf")
        XCTAssertEqual(try Data(contentsOf: saved), Data([4]))
        XCTAssertEqual(try Data(contentsOf: wanted), Data([5]))
    }
}
