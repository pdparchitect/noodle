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
