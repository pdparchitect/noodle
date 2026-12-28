// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import HubClient
import XCTest

/// Backgrounds and forwarding, as Noodle for Windows offers them.
extension ChatsTests {
    func testABackgroundChosenHereOrElsewhereShowsAndGoes() async throws {
        hub.answering = { request in
            if case .setBackground(let choice) = request { return .background(LinkBackground(preset: choice.preset)) }
            return nil
        }
        let chats = try await joinedChats()
        try await chats.reload()
        let thread = try XCTUnwrap(chats.listedThreads.first)

        try await chats.setBackground(preset: "ocean", for: thread)
        XCTAssertEqual(chats.thread(thread.id)?.background?.preset, "ocean")
        XCTAssertTrue(hub.requests.contains(.setBackground(LinkBackgroundChoice(conversationID: hub.conversationID, preset: "ocean"))))

        try await chats.apply(.backgroundChanged(conversationID: hub.conversationID, background: LinkBackground(preset: "dusk")))
        XCTAssertEqual(chats.thread(thread.id)?.background?.preset, "dusk")

        try await chats.setBackground(preset: nil, for: thread)
        XCTAssertNil(chats.thread(thread.id)?.background?.preset)
    }

    func testAForwardedFileGoesToTheOtherConversationAsItWas() async throws {
        let chats = try await joinedChats()
        try await chats.reload()
        let thread = try XCTUnwrap(chats.listedThreads.first)
        let file = directory.appendingPathComponent("plan.txt")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("The plan".utf8).write(to: file)
        try await chats.send("", files: [file], to: thread)
        let message = try XCTUnwrap(chats.messages(of: thread).last)

        try await chats.forward(try XCTUnwrap(message.attachments.first), of: message, saying: "For you", to: thread, in: chats)

        let forwarded = try XCTUnwrap(chats.messages(of: thread).last)
        XCTAssertEqual(forwarded.body, "For you")
        XCTAssertEqual(forwarded.attachments.map(\.filename), ["plan.txt"])
        XCTAssertEqual(Set(hub.files.values.map { String(decoding: $0.data, as: UTF8.self) }), ["The plan"])
        XCTAssertEqual(hub.files.count, 2, "The file goes up again, as a file of the other conversation")
    }
}

extension ChatsTests {
    /// The small copies of pictures kept for a Hub's backgrounds go once no conversation uses them, but only once the
    /// Hub's conversations have loaded: a Hub that cannot be reached keeps every copy.
    func testALoadedHubForgetsTheBackgroundPicturesNoConversationUses() async throws {
        let used = "\(UUID().uuidString).jpg", old = "\(UUID().uuidString).jpg"
        let fake = try XCTUnwrap(hub)
        hub.answering = { request in
            guard case .bots = request else { return nil }
            var bot = fake.bot()
            bot.background = LinkBackground(media: used, mediaKind: "image")
            return .bots([bot])
        }
        let chats = try await joinedChats()
        let folder = chats.pairing.directory.appendingPathComponent("Backgrounds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in [used, old] { try Data([0xFF, 0xD8]).write(to: folder.appendingPathComponent(name)) }
        let kept = { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }

        try await chats.apply(.backgroundChanged(conversationID: fake.conversationID, background: LinkBackground(preset: "dusk")))
        XCTAssertEqual(kept(), [used, old], "Nothing goes before the Hub's conversations load")

        try await chats.reload()
        XCTAssertEqual(kept(), [used])

        try await chats.apply(.backgroundChanged(conversationID: fake.conversationID, background: LinkBackground(preset: "dusk")))
        XCTAssertEqual(kept(), [], "A picture replaced on another device goes")
    }
}
