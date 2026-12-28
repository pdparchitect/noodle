// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import NoodleCore
import NoodleRuntime

@MainActor final class SharedInboxDeliveryTests: XCTestCase {
    func testOneUnreadableManifestDoesNotBlockOtherSharesAndCanBeRetried() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Workspace"))
        let bot = try repository.createAgent(named: "Builder")
        let inbox = SharedInbox(rootURL: root.appendingPathComponent("Sharing"))
        let damaged = SharedRequest(id: UUID(), conversationID: bot.conversation.id, body: "Waiting for repair", filenames: [])
        let good = SharedRequest(id: UUID(), conversationID: bot.conversation.id, body: "Ready", filenames: [])
        try inbox.publish(damaged)
        try inbox.publish(good)
        let manifest = inbox.rootURL.appendingPathComponent("Pending/\(damaged.id.uuidString.lowercased())/request.json")
        try Data("{".utf8).write(to: manifest, options: .atomic)
        var delivered: [UUID] = [], problems: [String] = []
        func drain(_ delivery: SharedInboxDelivery) async {
            await delivery.deliver(from: inbox, repository: repository,
                delivered: { delivered.append($0.id) }, problem: { problems.append($0) })
        }
        let delivery = SharedInboxDelivery()
        await drain(delivery)
        await drain(delivery)
        XCTAssertEqual(delivered, [good.id])
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.path))
        try JSONEncoder().encode(damaged).write(to: manifest, options: .atomic)
        await drain(SharedInboxDelivery())
        XCTAssertEqual(delivered, [good.id, damaged.id])
        XCTAssertTrue(try inbox.pending().isEmpty)
    }

    func testDeliveryContinuesPastMissingAttachmentAndRetriesItOnceOnReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Workspace"))
        try repository.prepare()
        let bot = try repository.createAgent(named: "Builder")
        let inbox = SharedInbox(rootURL: root.appendingPathComponent("Sharing"))
        let missing = SharedRequest(id: UUID(), conversationID: bot.conversation.id, body: "With file", filenames: ["notes.txt"])
        let good = SharedRequest(id: UUID(), conversationID: bot.conversation.id, body: "Text only", filenames: [])
        let bytes = Data("notes".utf8)
        try bytes.write(to: inbox.draftDirectory(missing.id).appendingPathComponent("notes.txt"))
        try inbox.publish(missing)
        try inbox.publish(good)
        let attachment = try XCTUnwrap(inbox.files(for: missing).first)
        try FileManager.default.removeItem(at: attachment)

        let delivery = SharedInboxDelivery()
        var messages: [String] = [], problems: [String] = []
        func drain(_ delivery: SharedInboxDelivery) async {
            await delivery.deliver(from: inbox, repository: repository,
                delivered: { messages.append($0.body) }, problem: { problems.append($0) })
        }
        await drain(delivery)
        XCTAssertEqual(messages, [good.body])
        XCTAssertEqual(problems.count, 1)
        XCTAssertEqual(try inbox.pending().map(\.id), [missing.id])
        try bytes.write(to: attachment)
        await drain(delivery)
        XCTAssertEqual(problems.count, 1)
        XCTAssertEqual(messages, [good.body])
        await drain(SharedInboxDelivery())
        XCTAssertEqual(messages, [good.body, missing.body])
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(try inbox.pending().isEmpty)
        XCTAssertEqual(try repository.loadMessages(conversationID: bot.conversation.id).count, 2)
    }

    func testPickerPublishesDisplayTitlesInNaturalOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = SharedInbox(rootURL: root)
        let group = BotConversation(displayName: "Group", kind: .group, participantIDs: [])
        let bot = BotConversation(displayName: "Bot", kind: .direct, participantIDs: [UUID()])
        SharedInboxDelivery.publish([group, bot], to: inbox) { $0.kind == .group ? "Team 10" : "Team 2" }
        XCTAssertEqual(try inbox.loadDestinations(), [
            ShareDestination(id: bot.id, name: "Team 2", isGroup: false),
            ShareDestination(id: group.id, name: "Team 10", isGroup: true)
        ])
    }
}
