// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

/// Bots nobody chose an icon for are given a face, once; whatever a person chose stays.
@MainActor final class BotFaceGivingTests: XCTestCase {
    private func repository() throws -> WorkspaceRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-faces-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        return repository
    }

    /// As Noodle opened again: nothing remembered but what is on disk.
    private func relaunched(_ repository: WorkspaceRepository) -> WorkspaceRepository {
        WorkspaceRepository(rootURL: repository.rootURL)
    }

    /// Gives every bot that needs one a face, each its name, so a test sees whose it is.
    @discardableResult private func giveFaces(_ repository: WorkspaceRepository) async -> [String] {
        await repository.giveFaces(where: { _ in true }, choosing: { names, _ in names.map { Data($0.utf8) } }).map(\.displayName).sorted()
    }

    private func agent(_ id: UUID, _ repository: WorkspaceRepository) throws -> AgentRecord {
        try XCTUnwrap(relaunched(repository).loadAgents().first { $0.id == id })
    }

    /// Saves the bot as an editor does, with this picture and symbol.
    private func save(_ agent: AgentRecord, picture: Data?, symbol: String?, in repository: WorkspaceRepository) throws {
        _ = try repository.updateAgent(agent, displayName: agent.displayName, harnessIdentifier: nil, modelIdentifier: nil,
                                       reasoningEffort: nil, avatarSymbolName: symbol, avatarImageData: picture)
    }

    func testOnlyBotsKeptHereOnTheDefaultSymbolAreGivenAFace() async throws {
        let repository = try repository()
        let worn = Data([1, 2, 3])
        _ = try repository.createAgent(named: "Plain")
        _ = try repository.createAgent(named: "Sparkles", avatarSymbolName: "sparkles")
        let archived = try repository.createAgent(named: "Archived").agent
        _ = try repository.setAgentArchived(true, agentID: archived.id)
        let bolt = try repository.createAgent(named: "Bolt", avatarSymbolName: "bolt.fill").agent
        let pictured = try repository.createAgent(named: "Pictured", avatarImageData: worn).agent
        let elsewhere = try repository.createAgent(named: "Elsewhere").agent

        let given = await repository.giveFaces(where: { $0 != elsewhere.id }, choosing: { names, taken in
            XCTAssertEqual(taken, [worn], "Those worn already are known, so none is given twice")
            return names.map { Data($0.utf8) }
        })
        XCTAssertEqual(given.map(\.displayName).sorted(), ["Archived", "Plain", "Sparkles"])
        for bot in given { XCTAssertEqual(try agent(bot.id, repository).avatarImageData, Data(bot.displayName.utf8)) }
        XCTAssertNotNil(try agent(archived.id, repository).archivedAt, "Still archived")
        XCTAssertNil(try agent(bolt.id, repository).avatarImageData, "A person gave it that symbol")
        XCTAssertEqual(try agent(pictured.id, repository).avatarImageData, worn)
        XCTAssertNil(try agent(elsewhere.id, repository).avatarImageData, "Another app gives it its own")

        let again = await giveFaces(relaunched(repository))
        XCTAssertEqual(again, ["Elsewhere"], "Each only once")
    }

    /// An app that gave its bots symbols itself, as Pion does its starter team, names them; one a person chose still stays.
    func testAFaceReplacesTheSymbolsAnAppGaveItsBotsItself() async throws {
        let repository = try repository()
        let lead = try repository.createAgent(named: "Lead", avatarSymbolName: "star.fill").agent
        let chosen = try repository.createAgent(named: "Chosen", avatarSymbolName: "bolt.fill").agent
        try save(chosen, picture: nil, symbol: "star.fill", in: repository)
        _ = try repository.createAgent(named: "Bolt", avatarSymbolName: "bolt.fill")
        _ = try repository.createAgent(named: "Plain")

        let given = await repository.giveFaces(where: { _ in true }, replacing: ["star.fill"],
                                               choosing: { names, _ in names.map { Data($0.utf8) } })
        XCTAssertEqual(given.map(\.displayName).sorted(), ["Lead", "Plain"])
        XCTAssertEqual(try agent(lead.id, repository).avatarImageData, Data("Lead".utf8))
        XCTAssertNil(try agent(chosen.id, repository).avatarImageData)
    }

    func testGivingAFaceChangesNothingElse() async throws {
        let repository = try repository()
        let made = try repository.createAgent(named: "Ada", backstory: "Counts.", now: Date(timeIntervalSince1970: 1_000_000))
        let instructions = repository.directory(for: made.agent).appendingPathComponent("AGENTS.md")
        try Data("untouched".utf8).write(to: instructions)
        await giveFaces(repository)

        var expected = made.agent
        expected.avatarImageData = Data("Ada".utf8)
        XCTAssertEqual(try agent(made.agent.id, repository), expected, "Not even when it was edited")
        XCTAssertEqual(try repository.loadConversations(), [made.conversation])
        XCTAssertEqual(try repository.loadUnreadConversationIDs(), [])
        XCTAssertEqual(try repository.loadAgentBackstory(made.agent), "Counts.")
        XCTAssertEqual(try String(contentsOf: instructions, encoding: .utf8), "untouched")
    }

    func testAFaceTakenOffNeverComesBack() async throws {
        let repository = try repository()
        let bot = try repository.createAgent(named: "Ada", avatarSymbolName: "sparkles").agent
        await giveFaces(repository)
        let faced = try agent(bot.id, repository)
        XCTAssertNotNil(faced.avatarImageData)

        try save(faced, picture: nil, symbol: "sparkles", in: repository)
        var given = await giveFaces(relaunched(repository))
        XCTAssertEqual(given, [])
        XCTAssertNil(try agent(bot.id, repository).avatarImageData)

        // Nor after an edit saved from a copy made before the face was taken off.
        try save(bot, picture: nil, symbol: "sparkles", in: repository)
        given = await giveFaces(relaunched(repository))
        XCTAssertEqual(given, [])
    }

    func testGoingBackToTheDefaultSymbolIsAChoice() async throws {
        let repository = try repository()
        let bot = try repository.createAgent(named: "Bolt", avatarSymbolName: "bolt.fill").agent
        try save(bot, picture: nil, symbol: "sparkles", in: repository)
        let given = await giveFaces(relaunched(repository))
        XCTAssertEqual(given, [])
    }

    /// An editor that opened before the bot got its face, and saves only a new name, takes no face off on purpose.
    func testAnEditThatLeavesTheIconAloneIsNotAChoice() async throws {
        let repository = try repository()
        let bot = try repository.createAgent(named: "Ada").agent
        await giveFaces(repository)
        try save(bot, picture: nil, symbol: "sparkles", in: repository)
        XCTAssertNil(try agent(bot.id, repository).avatarImageData)
        let given = await giveFaces(relaunched(repository))
        XCTAssertEqual(given, ["Ada"])
    }

    func testABotMadeInAnEditorKeepsItsSymbolAndOneMadeWithoutGetsAFace() async throws {
        let repository = try repository()
        _ = try repository.createAgent(named: "Edited", avatarSymbolName: "sparkles", iconChosen: true)
        _ = try repository.createAgent(named: "Imported", avatarSymbolName: "sparkles")
        let given = await giveFaces(relaunched(repository))
        XCTAssertEqual(given, ["Imported"])
    }

    func testAnIconChosenMeanwhileWins() async throws {
        let repository = try repository()
        let bot = try repository.createAgent(named: "Ada").agent
        let given = await repository.giveFaces(where: { _ in true }, choosing: { names, _ in
            _ = try? repository.updateAgent(bot, displayName: "Ada", harnessIdentifier: nil, modelIdentifier: nil,
                                            reasoningEffort: nil, avatarSymbolName: "bolt.fill")
            return names.map { Data($0.utf8) }
        })
        XCTAssertEqual(given, [])
        XCTAssertNil(try agent(bot.id, repository).avatarImageData)
        XCTAssertEqual(try agent(bot.id, repository).avatarSymbolName, "bolt.fill")
    }

    /// The machine a bot moved to gives it its face; the one left behind, only once it is brought back.
    func testABotMovedOutIsLeftToWhereItWent() async throws {
        let repository = try repository()
        let bot = try repository.createAgent(named: "Ada").agent
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-faces-export-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        _ = try repository.moveOut(bots: [bot.id], groups: [], into: folder)
        var given = await giveFaces(repository)
        XCTAssertEqual(given, [])
        _ = try repository.setAgentArchived(false, agentID: bot.id)
        given = await giveFaces(repository)
        XCTAssertEqual(given, ["Ada"])
    }
}
