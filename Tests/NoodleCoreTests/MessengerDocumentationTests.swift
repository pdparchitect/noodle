// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import ComputerBridge
import BrowserBridge
@testable import NoodleCore

final class MessengerDocumentationTests: XCTestCase {
    func testBootstrapRoutesEveryWakeToSkillWithoutDuplicatingDetails() {
        let bootstrap = MessengerDocumentation.bootstrapInstructions
        XCTAssertTrue(bootstrap.contains(".agents/skills/messenger/SKILL.md"))
        for reason in AgentWakeReason.allCases {
            XCTAssertTrue(bootstrap.contains(reason.rawValue))
        }
        XCTAssertFalse(bootstrap.contains(MessengerDocumentation.transportInstructions))
        XCTAssertFalse(bootstrap.contains("--get-latest"))
        XCTAssertLessThan(bootstrap.count, 1_000)
        XCTAssertLessThan(bootstrap.count, MessengerDocumentation.skillInstructions.count / 4)
    }

    func testEveryRuntimeCaseHasGuidance() throws {
        let entries = MessengerDocumentation.eventReferences
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "Event identifiers must be unique.")
        for entry in entries {
            XCTAssertFalse(entry.guidance.isEmpty, entry.id)
            XCTAssertFalse(entry.fields.isEmpty, entry.id)
            XCTAssertFalse(entry.recipients.isEmpty, entry.id)
            XCTAssertTrue(MessengerDocumentation.skillInstructions.contains(entry.guidance), entry.id)
        }
        XCTAssertEqual(Set(AgentWakeReason.allCases.map(\.rawValue)),
                       Set(AgentWakeReason.allCases.map { $0.reference.id }))
        for command in MessengerCommandKind.allCases {
            XCTAssertFalse(command.guidance.isEmpty)
            XCTAssertTrue(command.usage.hasPrefix(command.rawValue))
            XCTAssertTrue(MessengerDocumentation.cliHelp(handlesToolRequests: true).contains(command.usage))
        }
    }

    /// A bot told to keep doing something does a full round on each heartbeat instead of finishing silently.
    func testHeartbeatTreatsStandingAssignmentsAsWork() {
        let guidance = AgentWakeReason.heartbeat.reference.guidance
        XCTAssertTrue(guidance.contains("standing assignment"))
        XCTAssertTrue(guidance.contains("do its next round in full"))
        XCTAssertTrue(guidance.contains("finish silently"))
        XCTAssertTrue(guidance.contains("assignments.md"))
    }

    /// Nothing else asks a bot to touch its status, so every wake that may start or end work reminds it.
    func testEveryWorkingWakeRemindsTheBotToKeepItsStatusCurrent() {
        for reason in [AgentWakeReason.inboxChanged, .heartbeat, .wake, .runtimeRecovered] {
            let guidance = reason.reference.guidance
            XCTAssertTrue(guidance.contains("--set-status"), reason.rawValue)
            XCTAssertTrue(guidance.contains("--clear-status"), reason.rawValue)
        }
        let help = MessengerCommandKind.setStatus.guidance
        XCTAssertTrue(help.contains("present tense"), help)
        XCTAssertTrue(help.contains("waiting on"), help)
    }

    /// Bots in several groups need a rule for where each message goes, or they post work where it does not belong.
    /// A task's note is a short status in plain words, which is what people read in the task list.
    func testATaskNoteIsAShortPlainStatus() {
        for command in [MessengerCommandKind.addTask, .updateTask] {
            let guidance = command.guidance
            XCTAssertTrue(guidance.contains("--note is a sentence or two in plain words"), command.rawValue)
            XCTAssertTrue(guidance.contains("at most \(AgentTaskLimits.noteLength) characters"), command.rawValue)
        }
    }

    /// What a bot is told once, when its session starts: messages can arrive while it works, a stop Noodle makes
    /// to deliver them is not the user stopping it, and long commands run in the background. Claude Code takes
    /// it as part of its system prompt; harnesses without one read it in the skill.
    func testSessionsStartKnowingHowMessagesArriveMidWork() throws {
        let instructions = MessengerDocumentation.sessionInstructions
        XCTAssertTrue(instructions.contains("Run commands that may take more than a minute in the background"))
        XCTAssertTrue(instructions.contains("not your user"))
        let arguments = try ClaudeLaunch.arguments(sessionID: UUID(), resumeSession: false, model: nil, effort: nil, restricted: true)
        let flag = try XCTUnwrap(arguments.firstIndex(of: "--append-system-prompt"))
        XCTAssertEqual(arguments[flag + 1], instructions)
        XCTAssertTrue(MessengerDocumentation.skillInstructions.contains(instructions))
    }

    /// Stop leaves a "You stopped" notice in the bot's conversation; the bot reads it, unread, in its next turn,
    /// and takes it as its user stopping it rather than a stop Noodle made to deliver messages.
    func testABotKnowsTheNoticeOfItsUserStoppingIt() {
        XCTAssertTrue(MessengerDocumentation.sessionInstructions.contains("says \"You stopped\" and your name"))
        let notice = MessengerDeliveryKind.systemNotice.reference.guidance
        XCTAssertTrue(notice.contains("\"You stopped\""))
        XCTAssertTrue(notice.contains("do not resume that work"))
    }

    func testMessagesSayWhichConversationToUse() {
        let guidance = MessengerDeliveryKind.message.reference.guidance
        XCTAssertTrue(guidance.contains("description"))
        XCTAssertTrue(guidance.contains("without a description, its name"))
        XCTAssertTrue(guidance.contains("where it was asked"))
        XCTAssertTrue(guidance.contains("not a member"))
        XCTAssertTrue(guidance.contains("For Noodle Media:"))
        XCTAssertTrue(guidance.contains("only when you are addressed"))
    }

    /// Organize moves recurring work out of preferences.md and tidies the rest without dropping anything owed.
    func testOrganizeTidiesTheBotsOwnFiles() {
        let guidance = AgentWakeReason.organize.reference.guidance
        for file in ["assignments.md", "preferences.md", "memory.md", ".agents/skills/preferences-and-memory/SKILL.md"] {
            XCTAssertTrue(guidance.contains(file), file)
        }
        XCTAssertTrue(guidance.contains("open commitment"))
        XCTAssertTrue(MessengerDocumentation.skillInstructions.contains("### organize"))
    }

    /// The shared rules once, then one line per effect saying when to use it.
    func testEffectRulesAreStatedOnceAndEachEffectOnlySaysWhenToUseIt() {
        let rules = MessengerDocumentation.effectInstructions
        for text in [MessengerDocumentation.skillInstructions, MessengerDocumentation.cliHelp] {
            XCTAssertEqual(text.components(separatedBy: rules).count - 1, 1)
            XCTAssertEqual(text.components(separatedBy: "--request-id <uuid>` when retrying").count - 1, 1)
        }
        for kind in ConversationEffectKind.allCases {
            let guidance = kind.reference.guidance
            XCTAssertTrue(guidance.contains("`--effect \(kind.rawValue)`"), kind.rawValue)
            XCTAssertFalse(guidance.contains("--request-id"), kind.rawValue)
            XCTAssertLessThan(guidance.count, 200, kind.rawValue)
        }
    }

    func testEncodedDeliveryAndMessageFieldsAreDocumented() throws {
        let botID = UUID()
        let conversation = BotConversation(displayName: "Team", kind: .group, participantIDs: [botID])
        let me = MessengerIdentity(handle: .me, agentID: botID, displayName: "Bot")
        var message = ChatMessage(conversationID: conversation.id, author: .user, body: "Hello",
                                  delivery: .delivered, attachmentIDs: [UUID()])
        message.reactions = [MessageReaction(id: UUID(), author: .agent(botID), emoji: "✅", createdAt: Date())]
        message.reactionChanges = [MessageReactionChange(id: UUID(), conversationID: conversation.id,
            messageID: message.id, sequence: 1, author: .agent(botID), emoji: "✅", removed: false, createdAt: Date())]
        message.call = VoiceCallRecord(agentID: botID, endedAt: Date(), lines: [.init(.person, "Hello")])
        message.task = TaskReference(id: UUID(), agentID: botID, title: "Find a venue")
        message.interrupt = true
        message.imported = true
        message.share = UUID()
        message.quietArchiveNotice = true
        message.toolRequest = ToolRequest(id: message.id, botID: botID, conversationID: conversation.id, catalogueID: "gmail",
                                          name: "Gmail", summary: "Read email", iconName: "gmail", reason: "Find the receipt",
                                          createdAt: Date(), expiresAt: Date().addingTimeInterval(60), state: .waiting)
        var delivery = MessengerDelivery(me: me, conversation: conversation, participants: [me],
            sender: .init(handle: .user, displayName: "User"), message: message, attachments: [])
        delivery.reactions = [.init(emoji: "✅", sender: me)]
        delivery.reactionChange = .init(id: UUID(), emoji: "✅", removed: false, sender: me, createdAt: Date())

        func check<T: Encodable>(_ value: T, fields: [(String, String)]) throws {
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
            let documented = Set(fields.map { $0.0 })
            XCTAssertEqual(Set(wire.keys), documented)
            // Also detect new optional stored fields even when a fixture leaves them nil.
            XCTAssertEqual(Set(Mirror(reflecting: value).children.compactMap(\.label)), documented)
        }
        try check(message, fields: MessengerDocumentation.messageFields)
        try check(delivery, fields: MessengerDocumentation.deliveryFields)
        let link = ConversationAttachment(conversationID: conversation.id, originalFilename: "example.com.webloc",
            storedFilename: "link.webloc", mediaType: "application/x-webloc", byteCount: 100,
            url: URL(string: "https://example.com/page")!,
            voice: VoiceMessage(transcript: "Encoding coverage", duration: 1, waveform: [0.5], localeIdentifier: "en-GB"),
            card: LinkCard(title: "Example", detail: "https://example.com"),
            annotation: AttachmentAnnotation(source: ConversationAttachment(conversationID: conversation.id,
                originalFilename: "source.pdf", storedFilename: "source.pdf", mediaType: "application/pdf", byteCount: 10),
                quote: "Source text", comment: "Feedback"))
        try check(MessengerAttachment(attachment: link, absolutePath: "/fixture/link.webloc"), fields: MessengerDocumentation.attachmentFields)
        XCTAssertEqual(delivery.kind, .reactionChange)
        delivery.reactionChange = nil
        XCTAssertEqual(delivery.kind, .message)
        let notice = MessengerDelivery(me: me, conversation: conversation, participants: [me],
            sender: .init(handle: .system, displayName: "Noodle"),
            message: ChatMessage(conversationID: conversation.id, author: .system, body: "Joined", delivery: .delivered),
            attachments: [])
        XCTAssertEqual(notice.kind, .systemNotice)
    }

    func testAnnotationMetadataEncodingIsDocumented() throws {
        let source = ConversationAttachment(conversationID: UUID(), originalFilename: "Message.txt",
            storedFilename: "Message.txt", mediaType: "text/plain", byteCount: 10)
        let notes = [
            AttachmentAnnotation(source: source, quote: "Selected text", comment: "Feedback", sourceMessageID: UUID()),
            AttachmentAnnotation(source: source, comment: "Visual feedback", region: .init(x: 0, y: 0, width: 1, height: 1),
                pointContext: "Context from Preview")
        ]
        XCTAssertEqual(notes[1].forDelivery.comment, "Visual feedback\n\nContext from Preview")
        let guidance = try XCTUnwrap(MessengerDocumentation.attachmentFields.first { $0.0 == "annotation" }?.1)
        let deliveryFields = Set(Mirror(reflecting: notes[0]).children.compactMap(\.label)).subtracting(["pointContext"])
        var encoded = Set<String>()
        for note in notes {
            let delivered = note.forDelivery
            let data = try JSONEncoder().encode(delivered)
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            encoded.formUnion(wire.keys)
            XCTAssertEqual(try JSONDecoder().decode(AttachmentAnnotation.self, from: data), delivered)
        }
        XCTAssertEqual(encoded, deliveryFields)
        for field in encoded { XCTAssertTrue(guidance.contains(field), field) }
    }

    func testWorkspaceRefreshUsesCatalogueAndPreservesBotContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-docs-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Writer", backstory: "PRIVATE-BACKSTORY-TO-PRESERVE")
        let workspace = repository.directory(for: bot.agent)
        let guide = workspace.appendingPathComponent("AGENTS.md")
        try """
        # Noodle Agent

        ## Backstory

        This workspace edit must not replace the configured backstory.

        <!-- noodle:managed:start -->
        Obsolete runtime guidance.
        \(MessengerDocumentation.skillInstructions)
        <!-- noodle:managed:end -->
        """.write(to: guide, atomically: true, encoding: .utf8)
        let custom = workspace.appendingPathComponent(".agents/skills/custom", isDirectory: true)
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        try "My custom skill".write(to: custom.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        var browsers = BrowserAssignments()
        let browserID = UUID()
        browsers.browsers = [RemoteBrowser(id: browserID, name: "Work")]
        browsers.agents[bot.agent.id.uuidString] = [browserID]
        try browsers.save(root: root)
        try repository.synchronizeAgentWorkspace(bot.agent)
        let refreshed = try String(contentsOf: guide, encoding: .utf8)
        let skill = try String(contentsOf: workspace.appendingPathComponent(".agents/skills/messenger/SKILL.md"), encoding: .utf8)
        XCTAssertTrue(refreshed.contains("PRIVATE-BACKSTORY-TO-PRESERVE"))
        XCTAssertFalse(refreshed.contains("This workspace edit"))
        XCTAssertFalse(refreshed.contains("noodle:managed:"))
        XCTAssertFalse(refreshed.contains("Obsolete runtime guidance"))
        XCTAssertTrue(refreshed.contains(MessengerDocumentation.bootstrapInstructions))
        XCTAssertFalse(refreshed.contains("skills/browser"), "Noodle names no tool itself; generated skills are listed instead")
        XCTAssertFalse(refreshed.contains(MessengerDocumentation.skillInstructions))
        XCTAssertFalse(refreshed.contains(MessengerDocumentation.transportInstructions))
        XCTAssertTrue(skill.contains(MessengerDocumentation.skillInstructions))
        let claudeGuide = try String(contentsOf: workspace.appendingPathComponent("CLAUDE.md"), encoding: .utf8)
        XCTAssertEqual(claudeGuide, refreshed)
        XCTAssertFalse(skill.contains("PRIVATE-BACKSTORY-TO-PRESERVE"))
        XCTAssertEqual(try String(contentsOf: custom.appendingPathComponent("SKILL.md"), encoding: .utf8), "My custom skill")
    }

    func testDocumentedCommandsDispatchAndHelpUsesCatalogue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-cli-docs-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        // A harness that takes voice calls, so it can call.
        let bot = try repository.createAgent(named: "Tester", harnessIdentifier: HarnessProvider.codex.rawValue)
        let message = ChatMessage(conversationID: bot.conversation.id, author: .user, body: "Test", delivery: .delivered)
        try repository.append(message)
        let prefix = ["messenger", "--agent-directory", repository.directory(for: bot.agent).path]
        let conversation = ["--conversation", bot.conversation.id.uuidString]
        var wakeID = "", taskID = ""
        for command in MessengerCommandKind.allCases {
            let options: [String]
            switch command {
            case .help, .listEffects, .getLatest, .listConversations: options = []
            case .requestTool, .listToolRequests, .withdrawToolRequest: continue // Covered with a running broker in ToolRequestTests.
            case .tool: continue // Needs the app's tool bridge; covered by ToolCLITests.
            case .listBots, .addParticipant, .removeParticipant: continue // Needs a group lead; covered by LeadMembershipTests.
            case .withdrawApproval: continue // Needs a held call; covered by AgentApprovalTests.
            case .requestShare, .listShares, .useShare, .openShare, .withdrawShare: continue // Need the app; covered by PrivateSharesTests.
            case .effect: options = ["confetti"] + conversation
            case .listMessages, .listParticipants: options = conversation
            case .react, .unreact: options = conversation + ["--message", message.id.uuidString, "--emoji", "✅"]
            case .send: options = conversation + ["--body", "Reply"]
            case .setStatus: options = ["Busy"]
            case .clearStatus, .listWakes: options = []
            case .wakeIn: options = ["20m", "--note", "Check"]
            case .wakeAt: options = ["2099-01-01T00:00:00Z", "--note", "Later"]
            case .wakeEvery: options = ["0 9 * * *", "--note", "Daily"]
            case .cancelWake: options = [wakeID]
            case .call: options = ["--reason", "Checking in"]
            case .addTask: options = ["Write the notes"] + conversation
            case .updateTask: options = [taskID, "--state", "waiting", "--on", "user"]
            case .listTasks, .listApprovals, .listToolCatalogue: options = []
            }
            let result = MessengerCLI.runDirect(arguments: prefix + [command.rawValue] + options, environment: [:])
            XCTAssertEqual(result.exitCode, 0, "\(command): \(result.standardError)")
            if command == .wakeIn {
                wakeID = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any])?["id"] as? String)
            }
            if command == .addTask {
                taskID = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any])?["id"] as? String)
            }
            if command == .help {
                XCTAssertEqual(result.standardOutput, MessengerDocumentation.cliHelp + "\n")
            }
        }
    }
}
