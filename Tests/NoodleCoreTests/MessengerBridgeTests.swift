// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import AppletBridge
@testable import NoodleCore

final class MessengerBridgeTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!
    private var agent: AgentRecord!
    private var other: AgentRecord!
    private var conversation: BotConversation!
    private var privateConversation: BotConversation!
    private var broker: MessengerBroker!
    private var workspace: URL { repository.directory(for: agent) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        repository = WorkspaceRepository(rootURL: root)
        let a = try repository.createAgent(named: "Caller"), b = try repository.createAgent(named: "Other")
        agent = a.agent; other = b.agent; conversation = a.conversation; privateConversation = b.conversation
        broker = MessengerBroker(repository: repository)
        try broker.start(agents: [agent, other])
    }
    override func tearDownWithError() throws { broker?.stop(); try? FileManager.default.removeItem(at: root) }
    private func call(_ action: MessengerAction) throws -> MessengerCommandResult {
        try MessengerBridgeClient.request(action, workspace: workspace)
    }
    private func decode<T: Decodable>(_ result: MessengerCommandResult, as: T.Type) throws -> T {
        XCTAssertEqual(result.exitCode, 0, result.standardError)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: Data(result.standardOutput.utf8))
    }

    func testCLIUsesBrokerAndCannotReadNonmemberConversation() throws {
        let result = MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path, "--list-conversations"])
        let conversations = try decode(result, as: [BotConversation].self)
        XCTAssertEqual(conversations.map(\.id), [conversation.id])
        XCTAssertNotEqual(try call(.listMessages(conversationID: privateConversation.id)).exitCode, 0)
        XCTAssertNotEqual(try call(.listParticipants(conversationID: privateConversation.id)).exitCode, 0)
        XCTAssertNotEqual(try call(.send(conversationID: privateConversation.id, body: "forged", attachmentURLs: [])).exitCode, 0)
        XCTAssertFalse(try repository.loadMessages(conversationID: privateConversation.id).contains { $0.body == "forged" })
    }

    func testAttachingNoodletWithoutPreviewFailsAndTellsBotToPresent() throws {
        let bare = NoodletLink.url(for: UUID()), shown = NoodletLink.url(for: UUID())
        broker.noodletHasPreview = { $0 == shown }
        let refused = try call(.send(conversationID: conversation.id, body: "Two", attachmentURLs: [bare, shown]))
        XCTAssertNotEqual(refused.exitCode, 0)
        XCTAssertTrue(refused.standardError.contains(bare.absoluteString), refused.standardError)
        XCTAssertTrue(refused.standardError.contains("present"), refused.standardError)
        XCTAssertFalse(refused.standardError.contains(shown.absoluteString), refused.standardError)
        XCTAssertFalse(try repository.loadMessages(conversationID: conversation.id).contains { $0.body == "Two" })
        let sent = try call(.send(conversationID: conversation.id, body: "One", attachmentURLs: [shown]))
        XCTAssertEqual(sent.exitCode, 0, sent.standardError)
        XCTAssertEqual(sent.standardError, "")
    }

    /// The app may close a conversation to bots: they still read it, but posting, reacting and effects there are
    /// refused with the app's reason, while their other conversations take them as before.
    func testAConversationTheAppClosesTakesNothingFromBotsButStillReads() throws {
        let group = try repository.createGroup(named: "Closed", participantIDs: [agent.id], existingAgents: [agent, other])
        let sent = ChatMessage(conversationID: group.id, author: .user, body: "Closing this.", delivery: .queued)
        try repository.append(sent)
        broker.refusingPosts = { $0 == group.id ? "This is closed. Ask the person in your direct conversation to reopen it." : nil }
        let refused = try call(.send(conversationID: group.id, body: "one more thing", attachmentURLs: []))
        XCTAssertNotEqual(refused.exitCode, 0)
        XCTAssertTrue(refused.standardError.contains("Ask the person in your direct conversation to reopen it."), refused.standardError)
        XCTAssertNotEqual(try call(.react(conversationID: group.id, messageID: sent.id, emoji: "👍", present: true)).exitCode, 0)
        XCTAssertNotEqual(try call(.effect(conversationID: group.id, kind: "confetti", requestID: UUID())).exitCode, 0)
        XCTAssertFalse(try repository.loadMessages(conversationID: group.id).contains { $0.body == "one more thing" })
        XCTAssertEqual(try call(.listMessages(conversationID: group.id)).exitCode, 0, "a closed conversation could not be read")
        XCTAssertEqual(try call(.send(conversationID: conversation.id, body: "Can it be reopened?", attachmentURLs: [])).exitCode, 0)
    }

    func testMissingBridgeDoesNotFallBackToRepositoryFiles() throws {
        broker.stop()
        let mailbox = try WorkspaceMailbox(workspace: workspace, path: MessengerBridgeClient.path)
        mailbox.remove("session.json")
        let result = MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path, "--list-conversations"])
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(result.standardError.contains("bridge is unavailable"))
    }

    func testMembershipRevocationTakesEffectWithoutRestartingBroker() throws {
        let group = try repository.createGroup(named: "Shared", participantIDs: [agent.id, other.id], existingAgents: [agent, other])
        XCTAssertEqual(try call(.send(conversationID: group.id, body: "before removal", attachmentURLs: [])).exitCode, 0)
        _ = try repository.updateGroupParticipants(conversationID: group.id, participantIDs: [other.id], existingAgents: [agent, other])
        XCTAssertNotEqual(try call(.listMessages(conversationID: group.id)).exitCode, 0)
        XCTAssertNotEqual(try call(.listParticipants(conversationID: group.id)).exitCode, 0)
        XCTAssertNotEqual(try call(.send(conversationID: group.id, body: "after removal", attachmentURLs: [])).exitCode, 0)
        let deliveries = try decode(call(.getLatest(consumes: false)), as: [MessengerDelivery].self)
        XCTAssertFalse(deliveries.contains { $0.message.conversationID == group.id })
        XCTAssertFalse(try repository.loadMessages(conversationID: group.id).contains { $0.body == "after removal" })
    }

    func testOversizedInboxDrainsMessagesAndReactionsWithoutSkippingUnreadWork() throws {
        let group = try repository.createGroup(named: "Build", participantIDs: [agent.id], existingAgents: [agent])
        let body = String(repeating: "x", count: 5_000)
        let first = try repository.sendUserMessage(conversationID: conversation.id, body: body)
        let second = try repository.sendUserMessage(conversationID: conversation.id, body: body)
        let third = try repository.sendUserMessage(conversationID: group.id, body: body)
        try repository.togglePersonReaction("👍", on: first)
        try repository.togglePersonReaction("💚", on: first)
        let limit = 10_000 // One delivery fits, including its metadata and the broker envelope.
        func read(consuming: Bool) throws -> [MessengerDelivery] {
            let response = try MessengerCLI.readInbox(for: agent.id, repository: repository, consuming: consuming,
                                                       brokered: true, responseLimit: limit)
            XCTAssertLessThanOrEqual(try JSONEncoder().encode(response).count, limit)
            return try decode(response, as: [MessengerDelivery].self)
        }
        let peek = try read(consuming: false)
        XCTAssertEqual(peek.count, 1)
        XCTAssertEqual(try read(consuming: false), peek)
        var messageIDs: [UUID] = [], reactionIDs: [UUID] = []
        for index in 0..<5 {
            let page = try read(consuming: true)
            if index == 0 { XCTAssertEqual(page, peek) }
            let delivery = try XCTUnwrap(page.first)
            XCTAssertEqual(page.count, 1)
            if let reaction = delivery.reactionChange { reactionIDs.append(reaction.id) }
            else { messageIDs.append(delivery.message.id) }
            let stored = try [conversation.id, group.id].flatMap { try repository.loadMessages(conversationID: $0) }
            XCTAssertEqual(Set(stored.filter { $0.delivery == .delivered }.map(\.id)), Set(messageIDs))
        }
        XCTAssertEqual(Set(messageIDs), [first.id, second.id, third.id])
        XCTAssertEqual(Set(reactionIDs).count, 2)
        XCTAssertTrue(try read(consuming: true).isEmpty)
    }

    func testASingleDeliveryThatCannotFitStaysUnread() throws {
        let message = try repository.sendUserMessage(conversationID: conversation.id, body: String(repeating: "x", count: 2_000))
        XCTAssertThrowsError(try MessengerCLI.readInbox(for: agent.id, repository: repository, consuming: true,
                                                        brokered: true, responseLimit: 1_000))
        XCTAssertEqual(try repository.loadMessages(conversationID: conversation.id).first?.delivery, .queued)
        XCTAssertEqual(try decode(call(.getLatest(consumes: true)), as: [MessengerDelivery].self).map(\.message.id), [message.id])
    }

    func testPartialInboxNoticeDoesNotPreventDeliveryOfAMessageThatFitsExactly() throws {
        let body = String(repeating: "x", count: 2_000)
        let first = try repository.sendUserMessage(conversationID: conversation.id, body: body)
        let one = try MessengerCLI.readInbox(for: agent.id, repository: repository, consuming: false,
                                             brokered: true, responseLimit: MessengerBridgeClient.maxResponseBytes)
        let limit = try JSONEncoder().encode(one).count
        let second = try repository.sendUserMessage(conversationID: conversation.id, body: body)
        for (expected, partial) in [(first.id, true), (second.id, false)] {
            let response: MessengerCommandResult
            do {
                response = try MessengerCLI.readInbox(for: agent.id, repository: repository, consuming: true,
                                                      brokered: true, responseLimit: limit)
            } catch {
                return XCTFail("An individually deliverable message failed at the \(limit)-byte boundary: \(error)")
            }
            XCTAssertLessThanOrEqual(try JSONEncoder().encode(response).count, limit)
            XCTAssertEqual(response.standardError.contains("--get-latest"), partial)
            XCTAssertEqual(try decode(response, as: [MessengerDelivery].self).map(\.message.id), [expected])
        }
    }

    func testAnotherBotsTokenCannotAuthorizeRequestsFromCallerWorkspace() throws {
        let otherMailbox = try WorkspaceMailbox(workspace: repository.directory(for: other), path: MessengerBridgeClient.path)
        let otherSession = try JSONDecoder().decode(MCPBridgeSession.self, from: otherMailbox.read("session.json", limit: 4096))
        let ownMailbox = try WorkspaceMailbox(workspace: workspace, path: MessengerBridgeClient.path)
        // Even if a foreign token were known, the broker binds it to its own
        // workspace. Replacing the client session file cannot change identity.
        try ownMailbox.write(otherSession, named: "session.json")
        XCTAssertNotEqual(try call(.listMessages(conversationID: privateConversation.id)).exitCode, 0)
        XCTAssertNotEqual(try call(.send(conversationID: privateConversation.id, body: "impersonated", attachmentURLs: [])).exitCode, 0)
        XCTAssertFalse(try repository.loadMessages(conversationID: privateConversation.id).contains { $0.body == "impersonated" })
    }

    func testOversizedRequestIsRejectedBeforeCreatingMailboxRequest() throws {
        XCTAssertThrowsError(try call(.send(conversationID: conversation.id,
            body: String(repeating: "x", count: MessengerBridgeClient.maxRequestBytes), attachmentURLs: [])))
        let mailbox = try WorkspaceMailbox(workspace: workspace, path: MessengerBridgeClient.path)
        XCTAssertFalse(try mailbox.names().contains { $0.hasSuffix(".request") })
    }

    func testAttachmentUploadAndInboxCopyStayInsideCallerWorkspace() throws {
        let source = workspace.appendingPathComponent("picture.txt")
        try Data("own attachment".utf8).write(to: source)
        let sent = try decode(call(.send(conversationID: conversation.id, body: "file", attachmentURLs: [source])), as: ChatMessage.self)
        XCTAssertEqual(sent.attachments.count, 1)
        let deliveries = try decode(call(.listMessages(conversationID: conversation.id)), as: [MessengerDelivery].self)
        let file = try XCTUnwrap(deliveries.flatMap(\.attachments).first)
        XCTAssertTrue(file.absolutePath.hasPrefix(workspace.path + "/.noodle/messenger-attachments/"))
        XCTAssertEqual(try String(contentsOfFile: file.absolutePath, encoding: .utf8), "own attachment")
        XCTAssertFalse(file.absolutePath.hasPrefix(repository.conversationDirectory(id: conversation.id).path))
    }

    func testListingAgainLeavesExistingAttachmentCopiesAlone() throws {
        let attachment = try repository.importAttachment(data: Data("payload".utf8), originalFilename: "a.txt",
            into: conversation.id, mediaType: "text/plain")
        try repository.append(ChatMessage(conversationID: conversation.id, author: .user, body: "attachment",
            delivery: .queued, attachmentIDs: [attachment.id]))
        func copy() throws -> (path: String, inode: Any?) {
            let deliveries = try decode(call(.listMessages(conversationID: conversation.id)), as: [MessengerDelivery].self)
            let path = try XCTUnwrap(deliveries.flatMap(\.attachments).first).absolutePath
            return (path, try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber])
        }
        let first = try copy(), second = try copy()
        XCTAssertEqual(first.path, second.path)
        // A rewrite lands as a new file renamed into place, so the copy would change identity.
        XCTAssertEqual(first.inode as? Int, second.inode as? Int)
        XCTAssertEqual(try String(contentsOfFile: second.path, encoding: .utf8), "payload")
    }

    func testListingReturnsOnlyTheLatestPage() throws {
        for index in 0..<150 {
            try repository.append(ChatMessage(conversationID: conversation.id, author: .user, body: "message \(index)", delivery: .queued))
        }
        let deliveries = try decode(call(.listMessages(conversationID: conversation.id)), as: [MessengerDelivery].self)
        XCTAssertEqual(deliveries.count, MessengerCLI.messagePageSize)
        XCTAssertEqual(deliveries.last?.message.body, "message 149")

        let oldest = try XCTUnwrap(deliveries.first?.message.id)
        let result = MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path, "--list-messages",
            "--conversation", conversation.id.uuidString, "--before", oldest.uuidString])
        let earlier = try decode(result, as: [MessengerDelivery].self)
        XCTAssertEqual(earlier.last?.message.body, "message 49")
        XCTAssertTrue(earlier.contains { $0.message.body == "message 0" })
        XCTAssertFalse(earlier.contains { $0.message.id == oldest })
    }

    func testPagingOlderGroupHistoryKeepsTheLiveCopyAtThePageBoundary() throws {
        let group = try repository.createGroup(named: "Build", participantIDs: [agent.id], existingAgents: [agent])
        func post(_ body: String, at second: Int) throws -> ChatMessage {
            let message = ChatMessage(conversationID: group.id, author: .user, body: body,
                                      createdAt: Date(timeIntervalSince1970: TimeInterval(second)), delivery: .queued)
            try repository.append(message)
            return message
        }
        let first = try post("Initial request", at: 1)
        let live = try post("Updated instructions", at: 2)
        // An earlier Hub could append an imported copy of a live message with the device's timestamp.
        var copy = ChatMessage(id: live.id, conversationID: group.id, author: .user, body: "Earlier copy",
                               createdAt: Date(timeIntervalSince1970: 0), delivery: .delivered)
        copy.imported = true
        try repository.append(copy)
        var expected = [live.id]
        for index in 1..<MessengerCLI.messagePageSize {
            expected.append(try post("Update \(index)", at: 2 + index).id)
        }

        let command = ["messenger", "--agent-directory", workspace.path, "--list-messages", "--conversation", group.id.uuidString]
        let page = try decode(MessengerCLI.run(arguments: command), as: [MessengerDelivery].self)
        XCTAssertEqual(page.map(\.message.id), expected)
        let boundary = try XCTUnwrap(page.first?.message)
        XCTAssertEqual(boundary.body, live.body)
        let earlier = try decode(MessengerCLI.run(arguments: command + ["--before", boundary.id.uuidString]), as: [MessengerDelivery].self)
        XCTAssertEqual(earlier.map(\.message.id), [first.id])
        XCTAssertEqual(try repository.latestMessages(for: agent.id, in: group.id).map(\.message.id), [first.id] + expected)
    }

    func testPagingWithAMessageFromAnotherConversationReportsAMissingCursor() throws {
        let elsewhere = try repository.sendUserMessage(conversationID: privateConversation.id, body: "Separate conversation")
        _ = try repository.sendUserMessage(conversationID: conversation.id, body: "Current conversation")
        let result = try call(.listMessages(conversationID: conversation.id, before: elsewhere.id))
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(result.standardError.contains(WorkspaceError.missingMessage(elsewhere.id).localizedDescription), result.standardError)
        XCTAssertTrue(result.standardOutput.isEmpty)
    }

    func testListingWithAnEmptyBeforeArgumentDoesNotReturnTheNewestPage() {
        let result = MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path, "--list-messages",
            "--conversation", conversation.id.uuidString, "--before"])
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(result.standardOutput.isEmpty)
    }

    func testAttachmentCannotReadAnotherBotOrFollowALink() throws {
        let source = repository.directory(for: other).appendingPathComponent("private.txt")
        try Data("private".utf8).write(to: source)
        let link = workspace.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        for path in [source, link] {
            XCTAssertNotEqual(try call(.send(conversationID: conversation.id, body: "leak", attachmentURLs: [path])).exitCode, 0)
        }
        XCTAssertTrue(try repository.loadAttachments(conversationID: conversation.id).isEmpty)
    }

    func testRedirectedAttachmentDestinationDoesNotConsumeInboxOrOverwriteOtherBot() throws {
        let attachment = try repository.importAttachment(data: Data("payload".utf8), originalFilename: "a.txt",
            into: conversation.id, mediaType: "text/plain")
        try repository.append(ChatMessage(conversationID: conversation.id, author: .user, body: "attachment",
            delivery: .queued, attachmentIDs: [attachment.id]))
        let redirect = workspace.appendingPathComponent(".noodle/messenger-attachments")
        try FileManager.default.createSymbolicLink(at: redirect, withDestinationURL: repository.directory(for: other))
        XCTAssertNotEqual(try call(.getLatest(consumes: true)).exitCode, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.directory(for: other).appendingPathComponent(conversation.id.uuidString.lowercased()).path))
        try FileManager.default.removeItem(at: redirect)
        let deliveries = try decode(call(.getLatest(consumes: true)), as: [MessengerDelivery].self)
        XCTAssertTrue(deliveries.contains { $0.message.body == "attachment" })
    }

    func testForgedExpiredRevokedAndReplayedRequestsCannotSend() throws {
        let mailbox = try WorkspaceMailbox(workspace: workspace, path: MessengerBridgeClient.path)
        let session = try JSONDecoder().decode(MCPBridgeSession.self, from: mailbox.read("session.json", limit: 4096))
        func submit(_ request: MessengerBridgeRequest) throws -> MessengerCommandResult {
            let stem = request.id.uuidString.lowercased()
            mailbox.remove(stem + ".response")
            try mailbox.write(request, named: stem + ".request")
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if let data = try? mailbox.read(stem + ".response", limit: 1_048_576) {
                    return try JSONDecoder().decode(MessengerCommandResult.self, from: data)
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            throw HarnessSetupError("Broker did not answer the fixture request")
        }
        let action = MessengerAction.send(conversationID: conversation.id, body: "once", attachmentURLs: [])
        XCTAssertNotEqual(try submit(.init(session: "forged", action: action)).exitCode, 0)
        XCTAssertNotEqual(try submit(.init(session: session.token, action: action, expiresAt: Date().addingTimeInterval(-1))).exitCode, 0)
        let valid = MessengerBridgeRequest(session: session.token, action: action)
        XCTAssertEqual(try submit(valid).exitCode, 0)
        XCTAssertNotEqual(try submit(valid).exitCode, 0)
        broker.stop(); try broker.start(agents: [agent, other])
        XCTAssertNotEqual(try submit(.init(session: session.token, action: action)).exitCode, 0)
        XCTAssertEqual(try repository.loadMessages(conversationID: conversation.id).filter { $0.body == "once" }.count, 1)
    }

    /// A bot sets and clears only its own status, and Noodle hears of it to show it.
    func testABotSetsAndClearsItsOwnStatus() throws {
        let changed = expectation(description: "status change reported")
        changed.assertForOverFulfill = false
        broker.onAgentChanged = { [agent] id in if id == agent?.id { changed.fulfill() } }
        let result = MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path, "--set-status", " Reviewing PR 42 🔍 "])
        XCTAssertEqual(result.exitCode, 0, result.standardError)
        wait(for: [changed], timeout: 5)
        func status(of id: UUID) throws -> String? { try repository.loadAgents().first { $0.id == id }?.status }
        XCTAssertEqual(try status(of: agent.id), "Reviewing PR 42 🔍")
        XCTAssertNil(try status(of: other.id))
        // An edit made from a copy read before the status keeps it.
        _ = try repository.renameAgent(agent, to: "Renamed")
        XCTAssertEqual(try status(of: agent.id), "Reviewing PR 42 🔍")
        XCTAssertEqual(try call(.setStatus(nil)).exitCode, 0)
        XCTAssertNil(try status(of: agent.id))
    }

    /// A status says when it was set, so an old one does not read as current.
    func testAStatusRemembersWhenItWasSet() throws {
        func saved() throws -> AgentRecord { try XCTUnwrap(repository.loadAgents().first { $0.id == agent.id }) }
        let before = Date().timeIntervalSince1970.rounded(.down)
        XCTAssertEqual(try call(.setStatus("Reviewing PR 42")).exitCode, 0)
        let setAt = try XCTUnwrap(try saved().statusSetAt)
        XCTAssertGreaterThanOrEqual(setAt.timeIntervalSince1970, before)
        XCTAssertEqual(setAt.timeIntervalSince1970, setAt.timeIntervalSince1970.rounded(.down), "agent.json keeps whole seconds")
        // An edit made from a copy read before the status keeps when it was set.
        _ = try repository.renameAgent(agent, to: "Renamed")
        XCTAssertEqual(try saved().statusSetAt, setAt)
        XCTAssertTrue(try saved().isStatusStale(at: setAt.addingTimeInterval(3_601), after: 3_600))
        XCTAssertFalse(try saved().isStatusStale(at: setAt.addingTimeInterval(3_599), after: 3_600))
        XCTAssertEqual(try call(.setStatus(nil)).exitCode, 0)
        XCTAssertNil(try saved().statusSetAt)
    }

    /// A status is one short line, so it fits the bubble over a pinned bot.
    func testAStatusIsOneShortLine() throws {
        XCTAssertEqual(try call(.setStatus(String(repeating: "a", count: 60))).exitCode, 0)
        XCTAssertNotEqual(try call(.setStatus(String(repeating: "b", count: 61))).exitCode, 0)
        XCTAssertNotEqual(try call(.setStatus("Two\nlines")).exitCode, 0)
        XCTAssertNotEqual(try call(.setStatus("   ")).exitCode, 0)
        XCTAssertEqual(try repository.loadAgents().first { $0.id == agent.id }?.status, String(repeating: "a", count: 60))
    }

    /// A call rings only where something listens for it; elsewhere the bot is told to write instead.
    func testABotCallsOnlyWhereSomethingCanRing() throws {
        let caller = try repository.createAgent(named: "Theo", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        try broker.start(agents: [agent, other, caller])
        let workspace = repository.directory(for: caller)
        let refused = try MessengerBridgeClient.request(.requestCall(reason: "The build is broken"), workspace: workspace)
        XCTAssertNotEqual(refused.exitCode, 0)
        XCTAssertTrue(refused.standardError.contains("Calls are not available where you run"), refused.standardError)
        XCTAssertNil(repository.pendingCall(agentID: caller.id))

        let rang = expectation(description: "call reported")
        broker.onCallRequested = { id in if id == caller.id { rang.fulfill() } }
        let placed = MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path, "--call", "--reason", "The build is broken"])
        XCTAssertEqual(placed.exitCode, 0, placed.standardError)
        wait(for: [rang], timeout: 5)
        XCTAssertEqual(repository.pendingCall(agentID: caller.id)?.reason, "The build is broken")
    }
}
