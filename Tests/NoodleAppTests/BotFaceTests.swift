// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleBrand
import NoodleCore
import XCTest
@testable import Noodle

@MainActor final class BotFaceTests: XCTestCase {
    func testANewBotsFaceFollowsItsNameAndKeepsOneThatStillFits() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        f.store.voiceGuesser = VoiceGuesserFake(["Alfred": .masculine])

        // A generated name is known without asking the model; another name is guessed.
        let oscar = await f.store.fittingFace(forBotNamed: "Oscar", current: nil)
        XCTAssertEqual(oscar.flatMap(BotFaces.face(for:))?.presentation, .masculine)
        let alfred = await f.store.fittingFace(forBotNamed: "Alfred", current: nil)
        XCTAssertEqual(alfred.flatMap(BotFaces.face(for:))?.presentation, .masculine)

        // Renaming keeps the face while it still suits the name.
        let kept = await f.store.fittingFace(forBotNamed: "Owen", current: oscar)
        XCTAssertEqual(kept, oscar)
        let alex = await f.store.fittingFace(forBotNamed: "Alex", current: oscar)
        XCTAssertEqual(alex, oscar)
        let nora = await f.store.fittingFace(forBotNamed: "Nora", current: oscar)
        XCTAssertEqual(nora.flatMap(BotFaces.face(for:))?.presentation, .feminine)
    }

    /// Noodle opened again on the fixture's bots.
    private func reopened(_ f: StoreFixture) -> NoodleStore {
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        store.voiceGuesser = VoiceGuesserFake(nil)
        addTeardownBlock { @MainActor in store.stopMonitoring() }
        return store
    }

    func testThisMacsBotsAreGivenFacesAndTheCopiesOfAHubsBotsAreNot() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        // Pretend Ada is a copy of a bot on a joined Hub, while Grace is this Mac's own.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        let store = reopened(f)
        XCTAssertNotNil(store.hubMirror(forAgent: f.a.id))
        var expected = try XCTUnwrap(store.agents.first { $0.id == f.b.id })
        let order = store.conversations, processes = f.runtime.factory.processes.count

        await store.giveFaces().value
        let grace = try XCTUnwrap(store.agents.first { $0.id == f.b.id })
        XCTAssertTrue(BotFaces.fits(try XCTUnwrap(grace.avatarImageData), presentation: .feminine))
        expected.avatarImageData = grace.avatarImageData
        XCTAssertEqual(grace, expected, "Nothing else of it changed")
        XCTAssertEqual(try f.repository.loadAgents().first { $0.id == f.b.id }?.avatarImageData, grace.avatarImageData)
        XCTAssertNil(try f.repository.loadAgents().first { $0.id == f.a.id }?.avatarImageData, "Its Hub gives it one")
        XCTAssertEqual(store.conversations, order)
        XCTAssertEqual(try f.repository.loadUnreadConversationIDs(), [])
        XCTAssertEqual(f.runtime.factory.processes.count, processes)
        XCTAssertTrue(f.runtime.factory.processes.allSatisfy { $0.stops == 0 && $0.wakes == 0 && $0.notifications.isEmpty })
    }

    func testAFaceTakenOffInEditBotAndASymbolKeptInNewBotStay() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        f.store.voiceGuesser = VoiceGuesserFake(nil)
        await f.store.giveFaces().value
        let ada = try XCTUnwrap(f.store.agents.first { $0.id == f.a.id })
        XCTAssertNotNil(ada.avatarImageData)
        XCTAssertNotEqual(ada.avatarImageData, f.store.agents.first { $0.id == f.b.id }?.avatarImageData)

        XCTAssertTrue(f.store.updateAgent(ada, name: "Ada", harnessIdentifier: HarnessProvider.codex.rawValue, modelIdentifier: nil,
                                          reasoningEffort: nil, avatarSymbolName: "sparkles", avatarColorIndex: 0, avatarImageData: nil,
                                          publicDescription: "", backstory: ""), f.store.errorMessage ?? "")
        XCTAssertTrue(f.store.createAgent(named: "Nora", harnessIdentifier: HarnessProvider.codex.rawValue, modelIdentifier: nil,
                                          reasoningEffort: nil, avatarSymbolName: "sparkles", avatarColorIndex: 0, avatarImageData: nil,
                                          publicDescription: "", backstory: "", introduces: false), f.store.errorMessage ?? "")
        let store = reopened(f)
        await store.giveFaces().value
        XCTAssertEqual(Set(store.agents.filter { $0.avatarImageData == nil }.map(\.displayName)), ["Ada", "Nora"])
    }

    /// One bot's folder that can't be written keeps nobody else from getting a face, and that bot gets its own next time.
    func testAFaceThatCannotBeSavedIsTriedAgainNextLaunch() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        f.store.voiceGuesser = VoiceGuesserFake(nil)
        let package = f.repository.storage(for: f.a.id).package.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: package)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: package) }
        await f.store.giveFaces().value
        XCTAssertNil(f.store.agents.first { $0.id == f.a.id }?.avatarImageData)
        XCTAssertNotNil(f.store.agents.first { $0.id == f.b.id }?.avatarImageData)
        XCTAssertNil(f.store.errorMessage)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: package)
        let store = reopened(f)
        await store.giveFaces().value
        XCTAssertNotNil(store.agents.first { $0.id == f.a.id }?.avatarImageData)
    }
}
