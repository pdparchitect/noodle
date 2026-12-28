// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class MessengerIntegrityTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!
    private var sender: AgentRecord!
    private var recipient: AgentRecord!
    private var group: BotConversation!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        repository = WorkspaceRepository(rootURL: root)
        sender = try repository.createAgent(named: "Sender").agent
        recipient = try repository.createAgent(named: "Recipient").agent
        group = try repository.createGroup(named: "Reports", participantIDs: [sender.id, recipient.id],
                                           existingAgents: [sender, recipient])
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func inbox(_ action: MessengerAction, for agent: AgentRecord) throws -> [MessengerDelivery] {
        let response = MessengerCLI.perform(action, repository: repository, agentID: agent.id, brokered: true)
        XCTAssertEqual(response.exitCode, 0, response.standardError)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([MessengerDelivery].self, from: Data(response.standardOutput.utf8))
    }

    func testSendKeepsCommittedAttachmentAndReturnsReceiptWhenUnreadCountFails() throws {
        let workspace = repository.directory(for: sender)
        _ = try repository.latestMessages(for: sender.id)
        let cursor = workspace.appendingPathComponent(".noodle/inbox.json")
        let originalCursor = try Data(contentsOf: cursor)
        try Data("incomplete cursor".utf8).write(to: cursor)
        let source = workspace.appendingPathComponent("summary.txt")
        let bytes = Data("results".utf8)
        try bytes.write(to: source)
        let response = MessengerCLI.perform(.send(conversationID: group.id, body: "Ready", attachmentURLs: [source]),
                                            repository: repository, agentID: sender.id, brokered: true)
        let messages = try repository.loadMessages(conversationID: group.id)
        XCTAssertEqual(messages.map(\.body), ["Ready"])
        XCTAssertEqual(response.exitCode, 0, response.standardError)
        let attachments = try repository.loadAttachments(conversationID: group.id)
        XCTAssertEqual(attachments.map(\.id), messages.first?.attachments)
        if let file = attachments.first { XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(file)), bytes) }
        if response.exitCode == 0 {
            let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(response.standardOutput.utf8)) as? [String: Any])
            XCTAssertEqual((receipt["id"] as? String).flatMap(UUID.init(uuidString:)), messages.first?.id)
            let hint = try XCTUnwrap(receipt["next"] as? String)
            XCTAssertTrue(hint.contains("--get-latest"), hint)
            XCTAssertFalse(hint.contains("Inbox empty"), hint)
        }
        XCTAssertEqual(try Data(contentsOf: cursor), Data("incomplete cursor".utf8))
        try originalCursor.write(to: cursor)
        let deliveries = try inbox(.getLatest(consumes: true), for: recipient)
        XCTAssertEqual(deliveries.map(\.message.id), messages.map(\.id))
        if let file = try XCTUnwrap(deliveries.first).attachments.first {
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file.absolutePath)), bytes)
        } else { XCTFail("Recipient lost the sent file") }
    }

    func testDelayedCallAndShareKeepTheNewestConversationActivity() throws {
        let direct = try XCTUnwrap(repository.loadConversations().first { $0.participantIDs == [sender.id] })
        let newest = Date(timeIntervalSince1970: 4_000_000_000)
        let shared = SharedRequest(id: UUID(), conversationID: group.id, body: "Shared", filenames: [])
        for id in [direct.id, group.id] {
            _ = try repository.sendUserMessage(conversationID: id, body: "Newer activity from another device", now: newest)
        }
        _ = try repository.recordVoiceCall(agentID: sender.id, conversationID: direct.id, now: newest.addingTimeInterval(-60))
        _ = try repository.sendSharedMessage(shared, files: [])
        for id in [direct.id, group.id] {
            XCTAssertEqual(try repository.loadConversation(id: id).updatedAt, newest)
            XCTAssertEqual(try repository.loadMessages(conversationID: id).count, 2)
        }
    }

    #if os(macOS)
    func testSavedMessagesAndCallCardSucceedWhenConversationTimestampCannotBeWritten() throws {
        let direct = try XCTUnwrap(repository.loadConversations().first { $0.participantIDs == [sender.id] })
        let metadata = repository.conversationDirectory(id: direct.id).appendingPathComponent("conversation.json")
        // Lock only the timestamp's file. The transcript and attachments are still writable.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: metadata.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: metadata.path) }
        let file = repository.directory(for: sender).appendingPathComponent("summary.txt")
        let bytes = Data("report".utf8)
        try bytes.write(to: file)
        let response = MessengerCLI.perform(.send(conversationID: direct.id, body: "Bot reply", attachmentURLs: [file]),
                                            repository: repository, agentID: sender.id, brokered: true)
        XCTAssertEqual(response.exitCode, 0, response.standardError)
        XCTAssertNoThrow(try repository.sendUserMessage(conversationID: direct.id, body: "User reply"))
        XCTAssertNoThrow(try repository.recordVoiceCall(agentID: sender.id, conversationID: direct.id))
        let transcript = try repository.loadMessages(conversationID: direct.id)
        XCTAssertEqual(transcript.map(\.body), ["Bot reply", "User reply", "Voice call"])
        let saved = try XCTUnwrap(repository.loadAttachments(conversationID: direct.id).first)
        XCTAssertEqual(transcript.first?.attachments, [saved.id])
        XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(saved)), bytes)
    }

    func testUnwritableTranscriptFailsTheSendAndDiscardsOnlyItsAttachments() throws {
        let transcript = repository.conversationDirectory(id: group.id).appendingPathComponent("messages.json")
        let previous = try repository.sendUserMessage(conversationID: group.id, body: "Already here")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: transcript.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: transcript.path) }
        let source = repository.directory(for: sender).appendingPathComponent("report.txt")
        try Data("report".utf8).write(to: source)
        let result = MessengerCLI.perform(.send(conversationID: group.id, body: "New reply", attachmentURLs: [source]),
                                          repository: repository, agentID: sender.id, brokered: true)
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(result.standardOutput.isEmpty)
        XCTAssertEqual(try repository.loadMessages(conversationID: group.id).map(\.id), [previous.id])
        XCTAssertTrue(try repository.loadAttachments(conversationID: group.id).isEmpty)
    }
    #endif

    func testJSONAttachmentsSurviveSendProjectionAndRemovalByteForByte() throws {
        let source = repository.directory(for: sender).appendingPathComponent("report.json")
        let bytes = Data(#"{"build":42}"#.utf8)
        try bytes.write(to: source)
        let receipt = MessengerCLI.perform(.send(conversationID: group.id, body: "Report", attachmentURLs: [source]),
                                          repository: repository, agentID: sender.id, brokered: true)
        XCTAssertEqual(receipt.exitCode, 0, receipt.standardError)
        let stored = try XCTUnwrap(repository.loadAttachments(conversationID: group.id).first)
        XCTAssertEqual(stored.byteCount, Int64(bytes.count))
        XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(stored)), bytes)
        let visible = try XCTUnwrap(inbox(.getLatest(consumes: true), for: recipient).first?.attachments.first)
        XCTAssertEqual(visible.originalFilename, "report.json")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: visible.absolutePath)), bytes)
        try repository.removeAttachment(stored)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: repository.attachmentsDirectory(conversationID: group.id).path).isEmpty)
    }

    func testJSONBytesAndDeferredDownloadStaySeparateFromTheirRecords() throws {
        for filename in ["report.json", "settings.JSON"] {
            let bytes = Data(#"{"value":1}"#.utf8)
            let imported = try repository.importAttachment(data: bytes, originalFilename: filename, into: group.id, mediaType: "application/json")
            XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(imported)), bytes)
            let remote = try repository.recordAttachment(id: UUID(), originalFilename: filename, into: group.id,
                                                         mediaType: "application/json", byteCount: Int64(bytes.count))
            XCTAssertFalse(FileManager.default.fileExists(atPath: repository.attachmentFileURL(remote).path))
            let staging = root.appendingPathComponent(UUID().uuidString)
            try bytes.write(to: staging)
            let downloaded = try repository.keepAttachmentFile(remote, from: staging)
            XCTAssertEqual(try Data(contentsOf: downloaded), bytes)
            XCTAssertEqual(Set(try repository.loadAttachments(conversationID: group.id).map(\.id)), [remote.id, imported.id])
            try repository.removeAttachment(remote)
            try repository.removeAttachment(imported)
        }
    }

    func testRecordedFileWhosePayloadNameMatchesItsMetadataCanDownloadFromHub() throws {
        let id = UUID()
        let name = id.uuidString.lowercased() + ".json"
        let payload = Data(#"{"from":"hub"}"#.utf8)
        let metadata = ConversationAttachment(id: id, conversationID: group.id, originalFilename: "settings.json",
            storedFilename: name, mediaType: "application/json", byteCount: Int64(payload.count))
        let directory = repository.attachmentsDirectory(conversationID: group.id)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let originalRecord = try encoder.encode(metadata)
        try originalRecord.write(to: directory.appendingPathComponent(name))
        let listed = try XCTUnwrap(repository.loadAttachments(conversationID: group.id).first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.attachmentFileURL(listed).path))
        let staging = root.appendingPathComponent("download")
        try payload.write(to: staging)
        let cached = try repository.keepAttachmentFile(listed, from: staging)
        XCTAssertEqual(try Data(contentsOf: cached), payload)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(name)), originalRecord)
        let reopened = try XCTUnwrap(WorkspaceRepository(rootURL: root).loadAttachments(conversationID: group.id).first)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(reopened)), payload)
    }

    func testMixedCaseJSONRecordUsesOriginalBytesWhenTheFilesystemKeptBothFiles() throws {
        let id = UUID()
        let basename = id.uuidString.lowercased()
        let directory = repository.attachmentsDirectory(conversationID: group.id)
        let upper = directory.appendingPathComponent(basename + ".JSON")
        let lower = directory.appendingPathComponent(basename + ".json")
        let bytes = Data("[]".utf8)
        try bytes.write(to: upper)
        let distinct = !FileManager.default.fileExists(atPath: lower.path)
        let metadata = ConversationAttachment(id: id, conversationID: group.id, originalFilename: "report.JSON",
            storedFilename: upper.lastPathComponent, mediaType: "application/json", byteCount: Int64(bytes.count))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Publish the record with the same replacement operation as the repository.
        try AtomicFile.write(encoder.encode(metadata), to: lower)
        let loaded = try XCTUnwrap(repository.loadAttachments(conversationID: group.id).first)
        let payload = repository.attachmentFileURL(loaded)
        if distinct {
            XCTAssertEqual(try Data(contentsOf: payload), bytes)
        } else {
            XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
        }
    }

    func testFileImportCanRetryAfterTheAttachmentRecordFailsToSave() throws {
        let source = root.appendingPathComponent("report.txt")
        let bytes = Data("report".utf8)
        try bytes.write(to: source)
        let id = UUID()
        let directory = repository.attachmentsDirectory(conversationID: group.id)
        let occupied = directory.appendingPathComponent(id.uuidString.lowercased() + ".json")
        try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: false)
        XCTAssertThrowsError(try repository.importAttachment(from: source, into: group.id, mediaType: "text/plain", id: id))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [occupied.lastPathComponent])
        try FileManager.default.removeItem(at: occupied)
        do {
            let retried = try repository.importAttachment(from: source, into: group.id, mediaType: "text/plain", id: id)
            XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(retried)), bytes)
            XCTAssertEqual(try repository.loadAttachments(conversationID: group.id).map(\.id), [id])
        } catch { XCTFail("Retry with the same attachment ID failed: \(error)") }
    }

    func testFailedSendRollsBackOnlyTheNewFilesAndKeepsEarlierDeliveries() throws {
        let workspace = repository.directory(for: sender)
        let prior = try repository.importAttachment(data: Data("keep".utf8), originalFilename: "prior.txt",
                                                     into: group.id, mediaType: "text/plain")
        let original = try repository.sendUserMessage(conversationID: group.id, body: "Original", attachmentIDs: [prior.id])
        let file = workspace.appendingPathComponent("valid.txt")
        try Data("discard".utf8).write(to: file)
        for (body, urls) in [(" ", [file]), ("Two files", [file, workspace.appendingPathComponent("missing.txt")])] {
            let response = MessengerCLI.perform(.send(conversationID: group.id, body: body, attachmentURLs: urls),
                                                repository: repository, agentID: sender.id, brokered: true)
            XCTAssertNotEqual(response.exitCode, 0)
            XCTAssertEqual(try repository.loadMessages(conversationID: group.id).map(\.id), [original.id])
            XCTAssertEqual(try repository.loadAttachments(conversationID: group.id).map(\.id), [prior.id])
            XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(prior)), Data("keep".utf8))
        }
    }

    func testReactingToLiveMessageWithAnOlderImportedCopyUpdatesTheVisibleMessage() throws {
        let id = UUID()
        let history = ChatMessage(id: id, conversationID: group.id, author: .agent(sender.id),
                                  body: "Imported copy", delivery: .delivered)
        try repository.importMessages([history], into: group.id)
        let live = try repository.sendAgentMessage(agentID: sender.id, conversationID: group.id, body: "Live reply", id: id)
        _ = try inbox(.getLatest(consumes: true), for: recipient)
        for (emoji, expected) in [("👍", ["👍"]), ("👍", [])] {
            try repository.togglePersonReaction(emoji, on: live)
            let page = try inbox(.listMessages(conversationID: group.id), for: recipient)
            XCTAssertEqual(page.map(\.message.body), ["Live reply"])
            XCTAssertEqual(page.first?.reactions?.map(\.emoji), expected)
            let updates = try inbox(.getLatest(consumes: true), for: recipient)
            XCTAssertEqual(updates.map(\.message.body), ["Live reply"])
            XCTAssertEqual(updates.first?.reactionChange?.removed, expected.isEmpty)
            XCTAssertEqual(updates.first?.reactions?.map(\.emoji), expected)
            XCTAssertTrue(try inbox(.getLatest(consumes: true), for: recipient).isEmpty)
        }
        let reply = MessengerCLI.perform(.react(conversationID: group.id, messageID: id, emoji: "💚", present: true),
                                         repository: repository, agentID: sender.id, brokered: true)
        XCTAssertEqual(reply.exitCode, 0, reply.standardError)
        let visible = try inbox(.listMessages(conversationID: group.id), for: recipient)
        XCTAssertEqual(visible.first?.reactions?.map(\.emoji), ["💚"])
    }

    func testInboxProjectsFilesWithTheSameIDInSeparateConversationsIndependently() throws {
        let direct = try XCTUnwrap(repository.loadConversations().first { $0.participantIDs == [recipient.id] })
        let id = UUID()
        let contents = [direct.id: Data("direct".utf8), group.id: Data("group".utf8)]
        for (conversationID, bytes) in contents {
            let file = try repository.importAttachment(data: bytes, originalFilename: "report.txt", into: conversationID,
                                                        mediaType: "text/plain", id: id)
            _ = try repository.sendUserMessage(conversationID: conversationID, body: "See report", attachmentIDs: [file.id])
        }
        let deliveries = try inbox(.getLatest(consumes: true), for: recipient)
        XCTAssertEqual(deliveries.count, 2)
        var paths = Set<String>()
        for delivery in deliveries {
            let file = try XCTUnwrap(delivery.attachments.first)
            paths.insert(file.absolutePath)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file.absolutePath)), contents[delivery.conversation.id])
        }
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(try inbox(.getLatest(consumes: true), for: recipient).isEmpty)
    }
}
