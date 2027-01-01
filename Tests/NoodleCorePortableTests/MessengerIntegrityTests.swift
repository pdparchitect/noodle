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

    func testMirroredReactionsUpdateOnePageSilentlyAndKeepLocalBadgesAndHistory() throws {
        let first = try repository.sendUserMessage(conversationID: group.id, body: "A")
        let second = try repository.sendUserMessage(conversationID: group.id, body: "B")
        let untouched = try repository.sendUserMessage(conversationID: group.id, body: "C")
        let local = MessageAuthor.agent(sender.id), remote = MessageAuthor.agent(recipient.id)
        for (id, author) in [(first.id, remote), (first.id, local), (second.id, remote), (untouched.id, remote)] {
            try repository.setReaction(conversationID: group.id, messageID: id, author: author, emoji: "👍", present: true)
        }
        _ = try inbox(.getLatest(consumes: true), for: sender)
        let before = try repository.loadMessages(conversationID: group.id)
        func badge(_ author: MessageAuthor, _ emoji: String) -> MessageReaction {
            MessageReaction(id: UUID(), author: author, emoji: emoji, createdAt: Date())
        }
        let added = badge(.user, "✅")
        func apply() throws {
            try repository.replaceMirroredReactions(conversationID: group.id, byMessage: [
                first.id: [added, badge(remote, "👍"), badge(.user, "✅"), badge(local, "🔥")],
                second.id: [], UUID(): [badge(remote, "👀")]
            ], authors: [.user, remote], preserving: [:])
        }
        let reads = repository.transcriptReads.all
        try apply()
        XCTAssertEqual(repository.transcriptReads.all, reads + 1)
        let after = try repository.loadMessages(conversationID: group.id)
        XCTAssertEqual(after.map(\.id), before.map(\.id))
        XCTAssertEqual(after.map(\.reactionChanges), before.map(\.reactionChanges))
        let badges = try XCTUnwrap(after[0].reactions)
        XCTAssertEqual(Array(badges.dropLast()), before[0].reactions)
        XCTAssertEqual(badges.last?.id, added.id)
        XCTAssertEqual(after[1].reactions, [])
        XCTAssertEqual(after[2], before[2])
        XCTAssertTrue(try inbox(.getLatest(consumes: true), for: sender).isEmpty)
        let stamp = repository.messagesStamp(conversationID: group.id)
        try apply()
        XCTAssertEqual(repository.messagesStamp(conversationID: group.id), stamp)
    }

    func testMirroredReactionsProtectOnlyPendingPersonChoicesOnThatBubble() throws {
        let first = try repository.sendUserMessage(conversationID: group.id, body: "Yes?\n\nYes?")
        let second = try repository.sendUserMessage(conversationID: group.id, body: first.body)
        let pendingAdd = ReactionKey(emoji: "👍", part: .init(text: "Yes?"))
        let pendingRemoval = ReactionKey(emoji: "👍", part: .init(text: "Yes?", occurrence: 2))
        try repository.togglePersonReaction("👍", on: first, part: pendingAdd.part)
        try repository.togglePersonReaction("👍", on: first)
        let remote = MessageAuthor.agent(recipient.id)
        func badge(_ author: MessageAuthor, _ key: ReactionKey) -> MessageReaction {
            MessageReaction(id: UUID(), author: author, emoji: key.emoji, createdAt: Date(), part: key.part)
        }
        let person = badge(.user, pendingRemoval), bot = badge(remote, pendingRemoval)
        let differentEmoji = badge(.user, ReactionKey(emoji: "👀", part: pendingRemoval.part))
        try repository.replaceMirroredReactions(conversationID: group.id,
            byMessage: [first.id: [person, bot, differentEmoji], second.id: [person]],
            authors: [.user, remote], preserving: [first.id: [pendingAdd, pendingRemoval]])
        let saved = try repository.loadMessages(conversationID: group.id)
        XCTAssertEqual(saved[0].reactions?.map(\.key), [pendingAdd, pendingRemoval, differentEmoji.key])
        XCTAssertEqual(saved[0].reactions?.map(\.author), [.user, remote, .user])
        XCTAssertEqual(saved[1].reactions?.map(\.id), [person.id])
        XCTAssertNil(saved[1].reactionChanges)
    }

    func testBrokerKeepsLegacyAndTargetedReactionsSeparate() throws {
        let sent = try repository.sendUserMessage(conversationID: group.id, body: "First\n\nSecond")
        let legacy = """
        {"react":{"conversationID":"\(group.id)","messageID":"\(sent.id)","emoji":"✅","present":true}}
        """
        let targeted = MessengerAction.react(conversationID: group.id, messageID: sent.id, emoji: "✅", present: true,
                                              part: .init(text: "Second"))
        for data in [Data(legacy.utf8), try JSONEncoder().encode(targeted)] {
            let command = try JSONDecoder().decode(MessengerAction.self, from: data)
            let result = MessengerCLI.perform(command, repository: repository, agentID: sender.id, brokered: true)
            XCTAssertEqual(result.exitCode, 0, result.standardError)
        }
        let history = try inbox(.listMessages(conversationID: group.id), for: recipient)
        XCTAssertEqual(history.first?.reactions?.map(\.quote), [nil, "Second"])
    }

    func testRemovingAStaleReactionTwiceWritesOnlyOneChangeAndCannotRestoreIt() throws {
        var message = ChatMessage(conversationID: group.id, author: .agent(sender.id), body: "Updated", delivery: .delivered)
        message.reactions = [
            .init(id: UUID(), author: .user, emoji: "👍", createdAt: Date()),
            .init(id: UUID(), author: .user, emoji: "👍", createdAt: Date(), part: .init(text: "Original"))
        ]
        try repository.importMessages([message], into: group.id)

        for _ in 0..<2 {
            try repository.removePersonReaction("👍", on: message, part: .init(text: "Original"))
        }
        XCTAssertThrowsError(try repository.togglePersonReaction("👍", on: message, part: .init(text: "Original"))) {
            XCTAssertEqual($0 as? WorkspaceError, .invalidReactionPart)
        }
        let saved = try XCTUnwrap(repository.loadMessages(conversationID: group.id).first)
        XCTAssertEqual(saved.reactions?.map(\.id), message.reactions?.prefix(1).map(\.id))
        XCTAssertEqual(saved.reactionChanges?.count, 1)
        XCTAssertEqual(saved.reactionChanges?.first?.removed, true)
        XCTAssertEqual(saved.reactionChanges?.first?.part?.text, "Original")
    }

    func testSameEmojiOnSeveralBubblesAndTheWholeMessageStaysIndependent() throws {
        let sent = try repository.sendUserMessage(conversationID: group.id, body: "Ready?\n\nReady?")
        try repository.togglePersonReaction("👍", on: sent)
        let legacy = try XCTUnwrap(repository.loadMessages(conversationID: group.id).first)
        let encoded = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("\"part\""))
        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: encoded), legacy)

        try repository.togglePersonReaction("👍", on: sent, part: .init(text: "Ready?"))
        try repository.togglePersonReaction("👍", on: sent, part: .init(text: "Ready?", occurrence: 2))
        let updated = try repository.setReaction(conversationID: group.id, messageID: sent.id, author: .agent(sender.id),
                                                  emoji: "👍", present: true, part: .init(text: "Ready?"))
        XCTAssertEqual(updated.reactionGroups.map { $0.part?.occurrence }, [nil, 1, 2])
        XCTAssertEqual(updated.reactionGroups.map { $0.reactions.count }, [1, 2, 1])
        try repository.changePersonReaction("👍", to: "✅", on: sent, part: .init(text: "Ready?", occurrence: 2))
        try repository.removePersonReaction("👍", on: sent, part: .init(text: "Ready?"))
        let saved = try XCTUnwrap(repository.loadMessages(conversationID: group.id).first)
        XCTAssertEqual(saved.reactionGroups.map(\.emoji), ["👍", "👍", "✅"])
        XCTAssertEqual(saved.reactionGroups.map(\.isMine), [true, false, true])
        XCTAssertEqual(saved.reactionGroups.map { $0.part?.occurrence }, [nil, 1, 2])
    }

    func testMessengerReactionPartsReachHistoryAndFeedbackAndRejectUnknownTargets() throws {
        let file = try repository.importAttachment(data: Data("report".utf8), originalFilename: "report.txt",
                                                   into: group.id, mediaType: "text/plain")
        let tooLong = String(repeating: "x", count: 501)
        let message = try repository.sendUserMessage(conversationID: group.id, body: "Yes?\n\nYes?\n\n--get-latest\n\n" + tooLong,
                                                      attachmentIDs: [file.id])
        _ = try inbox(.getLatest(consumes: true), for: recipient)
        func run(_ options: [String], remove: Bool = false) -> Int32 {
            let base = ["messenger", remove ? "--unreact" : "--react", "--conversation", group.id.uuidString,
                        "--message", message.id.uuidString, "--emoji", "✅"]
            return MessengerCLI.runDirect(arguments: base + options,
                                          environment: ["NOODLE_WORKSPACE": repository.directory(for: sender).path]).exitCode
        }
        let second = ["--part", "Yes?", "--occurrence", "2"]
        let attachment = ["--attachment", file.id.uuidString]
        for invalid in [["--part"], ["--part", "Unknown"], ["--part", tooLong], ["--part", "Yes?", "--occurrence", "3"],
                        ["--occurrence", "2"], ["--part", "Yes?", "--occurrence", "0"], ["--attachment", UUID().uuidString],
                        ["--attach", file.id.uuidString], second + attachment] {
            XCTAssertNotEqual(run(invalid), 0, invalid.description)
        }
        XCTAssertTrue(try inbox(.getLatest(consumes: true), for: recipient).isEmpty)
        for target in [second, second, attachment, ["--part", "--get-latest"]] {
            XCTAssertEqual(run(target), 0, target.description)
        }
        let feedback = try inbox(.getLatest(consumes: true), for: recipient)
        XCTAssertEqual(feedback.count, 3)
        XCTAssertEqual(feedback.map { $0.reactionChange?.quote }, ["Yes?", nil, "--get-latest"])
        XCTAssertEqual(feedback.first?.reactionChange?.part?.text, "Yes?")
        XCTAssertEqual(feedback.first?.reactionChange?.part?.occurrence, 2)
        let page = try inbox(.listMessages(conversationID: group.id), for: recipient)
        let reactions = try XCTUnwrap(page.first?.reactions)
        XCTAssertEqual(reactions.map(\.part), feedback.map { $0.reactionChange?.part })
        XCTAssertEqual(reactions.map(\.quote), feedback.map { $0.reactionChange?.quote })
        XCTAssertEqual(reactions.compactMap { $0.part?.attachmentID }, [file.id])
        XCTAssertEqual(reactions.last?.part?.text, "--get-latest")
        XCTAssertEqual(run(second, remove: true), 0)
        let removal = try inbox(.getLatest(consumes: true), for: recipient)
        XCTAssertEqual(removal.count, 1)
        XCTAssertEqual(removal.first?.reactionChange?.removed, true)
        XCTAssertEqual(removal.first?.reactionChange?.part, reactions.first?.part)
        XCTAssertEqual(removal.first?.reactionChange?.quote, "Yes?")
        XCTAssertEqual(removal.first?.reactions, Array(reactions.dropFirst()))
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
