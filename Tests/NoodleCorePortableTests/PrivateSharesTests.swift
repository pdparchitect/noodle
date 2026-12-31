// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
import XCTest

/// What a person shares with a bot privately, from either side, on every system.
final class PrivateSharesTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!
    private var bot: AgentRecord!
    private var conversation: BotConversation!
    private var shares: PrivateShares!
    private var broker: MessengerBroker!
    private let key = PrivateShares.temporaryKey()
    private var workspace: URL { repository.directory(for: bot) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        repository = WorkspaceRepository(rootURL: root)
        let made = try repository.createAgent(named: "Ada")
        bot = made.agent; conversation = made.conversation
        shares = PrivateShares(repository: repository, key: key)
        broker = MessengerBroker(repository: repository)
        broker.shares = shares
        try broker.start(agents: [bot])
    }

    override func tearDownWithError() throws {
        broker?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func messenger(_ arguments: String...) -> MessengerCommandResult {
        MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path] + arguments)
    }

    /// Every file below the data folder, so nothing shared can hide in one.
    private func files(containing text: String) throws -> [String] {
        let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { (try? Data(contentsOf: $0))?.range(of: Data(text.utf8)) != nil }.map(\.path)
    }

    private func command(_ script: String) -> [String] {
        #if os(Windows)
        ["cmd.exe", "/c", script]
        #else
        ["/bin/sh", "-c", script]
        #endif
    }

    func testWhatIsSharedIsWrittenNowhereInPlainText() throws {
        let sent = try shares.share([.init(name: "STRIPE_KEY", secret: "sk-plain-1234"), .init(name: "Notes", filename: "notes.txt", data: Data("file-plain-5678".utf8))],
                                    with: bot.id, for: .hour)
        XCTAssertEqual(sent.message.share, sent.share.id)
        XCTAssertEqual(try repository.loadMessages(conversationID: conversation.id).last?.body, "Shared 2 items privately")
        XCTAssertEqual(try files(containing: "sk-plain-1234"), [])
        XCTAssertEqual(try files(containing: "file-plain-5678"), [])
    }

    func testABotAsksAndIsAnswered() throws {
        let answered = expectation(description: "The bot is woken")
        shares.onAnswered = { _, share in XCTAssertNotNil(share.outcomeNote); answered.fulfill() }
        let asked = messenger("--request-share", "--file", "Signing certificate", "--secret", "P12_PASSWORD", "--reason", "To sign the build")
        XCTAssertEqual(asked.exitCode, 0, asked.standardError)
        let request = try XCTUnwrap(shares.shares(of: bot.id).first)
        XCTAssertEqual(request.state, .waiting)
        XCTAssertEqual(request.items.map(\.variable), ["SIGNING_CERTIFICATE", "P12_PASSWORD"])
        let message = try XCTUnwrap(repository.loadMessages(conversationID: conversation.id).last)
        XCTAssertEqual(message.share, request.id)
        XCTAssertEqual(message.body, "To sign the build")

        XCTAssertThrowsError(try shares.answer(request.id, of: bot.id, with: [.init(name: "x", secret: "y")], for: .hour), "Everything asked for is needed")
        try shares.answer(request.id, of: bot.id, with: [.init(name: "x", filename: "dist.p12", data: Data("p12".utf8)), .init(name: "y", secret: "hunter2")], for: .hour)
        wait(for: [answered], timeout: 5)
        let listed = messenger("--list-shares").standardOutput
        XCTAssertTrue(listed.contains("dist.p12"), listed)
        XCTAssertFalse(listed.contains("hunter2"))
    }

    func testACommandGetsTheSecretAndItsFileOnlyWhileItRuns() throws {
        let share = try shares.share([.init(name: "TOKEN", secret: "tok-4417"), .init(name: "Config", filename: "a.txt", data: Data("cfg-9923".utf8))],
                                     with: bot.id, for: .hour).share
        #if os(Windows)
        let script = "if not \"%TOKEN%\"==\"tok-4417\" exit 3 & findstr cfg-9923 \"%CONFIG%\" >nul || exit 4 & exit 7"
        #else
        let script = "[ \"$TOKEN\" = tok-4417 ] || exit 3; [ \"$(cat \"$CONFIG\")\" = cfg-9923 ] || exit 4; exit 7"
        #endif
        let result = MessengerCLI.run(arguments: ["messenger", "--agent-directory", workspace.path, "--use-share", share.id.uuidString, "--"] + command(script))
        XCTAssertEqual(result.exitCode, 7, result.standardError)
        XCTAssertEqual(try files(containing: "cfg-9923"), [])
        XCTAssertEqual(try files(containing: "tok-4417"), [])
        XCTAssertEqual(shares.shares(of: bot.id).first?.state, .shared)
    }

    /// Messenger's own options after -- belong to the command.
    func testACommandKeepsItsOwnOptions() throws {
        let share = try shares.share([.init(name: "TOKEN", secret: "x")], with: bot.id, for: .hour).share
        let result = messenger("--use-share", share.id.uuidString, "--", "no-such-program", "-h", "--send")
        XCTAssertEqual(result.exitCode, 2)
        XCTAssertTrue(result.standardError.contains("no-such-program was not found"), result.standardError)
    }

    func testASingleUseShareWorksOnceAndSurvivesAMistypedCommand() throws {
        let share = try shares.share([.init(name: "TOKEN", secret: "x")], with: bot.id, for: .once).share
        XCTAssertEqual(messenger("--use-share", share.id.uuidString, "--", "no-such-program").exitCode, 2)
        XCTAssertEqual(shares.shares(of: bot.id).first?.state, .shared)
        let use = ["messenger", "--agent-directory", workspace.path, "--use-share", share.id.uuidString, "--"] + command("exit 0")
        XCTAssertEqual(MessengerCLI.run(arguments: use).exitCode, 0)
        XCTAssertEqual(shares.shares(of: bot.id).first?.state, .used)
        XCTAssertNotEqual(MessengerCLI.run(arguments: use).exitCode, 0)
    }

    func testOpenedFilesGoWhenTheShareIsRemovedAndSecretsAreNotOpened() throws {
        let share = try shares.share([.init(name: "TOKEN", secret: "secret-value"), .init(name: "Report", filename: "../../r.txt", data: Data("report-body".utf8))],
                                     with: bot.id, for: .day).share
        let opened = messenger("--open-share", share.id.uuidString)
        XCTAssertEqual(opened.exitCode, 0, opened.standardError)
        XCTAssertFalse(opened.standardOutput.contains("secret-value"))
        let copies = try files(containing: "report-body")
        XCTAssertEqual(copies.count, 1)
        XCTAssertTrue(copies.allSatisfy { $0.contains(bot.id.uuidString.lowercased() + "/workspace/.noodle/shares/") }, "\(copies)")
        try shares.end(share.id, of: bot.id)
        XCTAssertEqual(try files(containing: "report-body"), [])
        XCTAssertEqual(shares.shares(of: bot.id).first?.state, .removed)
        XCTAssertNil(shares.shares(of: bot.id).first?.items.last?.filename)
    }

    func testEveryChoiceExpiresEvenIfUnused() throws {
        XCTAssertEqual(PrivateShare.Expiry.allCases, [.once, .hour, .day])
        for expiry in PrivateShare.Expiry.allCases {
            let share = try shares.share([.init(name: "KEY", secret: "v")], with: bot.id, for: expiry).share
            XCTAssertEqual(share.once, expiry == .once)
            XCTAssertEqual(share.expiresAt, share.createdAt.addingTimeInterval(expiry == .hour ? 3_600 : 86_400))
        }
    }

    // TODO(Noodle 0.120.0, Hub 0.81.0): remove with PrivateShares.change's fallback. Milestones: Noodle 0.119.0, Hub 0.80.0.
    func testExistingIndefiniteSharesGetOneDayFromTheUpdateOnlyOnce() throws {
        broker.stop()
        let issued = Date().addingTimeInterval(-300_000)
        let old = try shares.share([.init(name: "KEY", secret: "v")], with: bot.id, for: .day, now: issued).share
        let records = root.appendingPathComponent("PrivateShares/\(bot.id.uuidString)/shares.json")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: records)) as? [[String: Any]])
        rows[0].removeValue(forKey: "expiresAt")
        try JSONSerialization.data(withJSONObject: rows).write(to: records)
        let started = Date()
        let updated = PrivateShares(repository: repository, key: key)
        let converted = try XCTUnwrap(updated.shares(of: bot.id).first)
        XCTAssertEqual(converted.id, old.id)
        XCTAssertEqual(converted.state, .shared)
        let end = try XCTUnwrap(converted.expiresAt)
        XCTAssertGreaterThanOrEqual(end, started.addingTimeInterval(86_399))
        XCTAssertLessThanOrEqual(end, Date().addingTimeInterval(86_400))
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: records)) as? [[String: Any]])
        XCTAssertEqual(saved.first?["expiresAt"] as? TimeInterval, end.timeIntervalSince1970)
        let restarted = PrivateShares(repository: repository, key: key)
        restarted.endExpired(now: end.addingTimeInterval(-60))
        XCTAssertEqual(restarted.shares(of: bot.id).first?.expiresAt, end)
        restarted.endExpired(now: end)
        XCTAssertEqual(restarted.shares(of: bot.id).first?.state, .expired)
    }

    func testAShareExpiresWithWhatItHeldEvenAfterARestart() throws {
        let start = Date()
        let share = try shares.share([.init(name: "Report", filename: "r.txt", data: Data("report-body".utf8))], with: bot.id, for: .hour, now: start).share
        XCTAssertEqual(messenger("--open-share", share.id.uuidString).exitCode, 0)
        let restarted = PrivateShares(repository: repository, key: key)
        restarted.endExpired(now: start.addingTimeInterval(3_000))
        XCTAssertEqual(restarted.shares(of: bot.id).first?.state, .shared)
        restarted.endExpired(now: start.addingTimeInterval(3_601))
        XCTAssertEqual(restarted.shares(of: bot.id).first?.state, .expired)
        XCTAssertEqual(try files(containing: "report-body"), [])
        let left = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("PrivateShares/\(bot.id.uuidString)").path)
        XCTAssertEqual(left, ["shares.json"])
    }

    func testForgettingABotDeletesItsSharesAndTheFilesItOpened() throws {
        let sent = try shares.share([PrivateShareContent(name: "Notes", filename: "n.txt", data: Data("plain-55".utf8))], with: bot.id, for: .day)
        XCTAssertEqual(messenger("--open-share", sent.share.id.uuidString).exitCode, 0)
        XCTAssertFalse(try files(containing: "plain-55").isEmpty)
        try shares.forget(bot.id)
        XCTAssertTrue(shares.shares(of: bot.id).isEmpty)
        XCTAssertEqual(try files(containing: "plain-55"), [])
        XCTAssertNotEqual(messenger("--open-share", sent.share.id.uuidString).exitCode, 0)
        try shares.forget(bot.id)
    }

    /// A bot whose agent.json cannot be read is set aside untouched, so what was shared with it is kept too.
    func testABotThatCannotBeLoadedForNowKeepsItsShares() throws {
        _ = try shares.share([PrivateShareContent(name: "KEY", secret: "v")], with: bot.id, for: .day)
        let configuration = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == "agent.json" })
        let saved = try Data(contentsOf: configuration)
        try Data("{".utf8).write(to: configuration)
        let restarted = PrivateShares(repository: WorkspaceRepository(rootURL: root), key: key)
        restarted.endExpired()
        try saved.write(to: configuration)
        XCTAssertEqual(restarted.shares(of: bot.id).map(\.state), [.shared])
    }

    /// A command that was killed deletes nothing, and a share can end just before its file is written.
    func testFilesLeftBehindAreDeletedInTime() throws {
        let share = try shares.share([PrivateShareContent(name: "Notes", filename: "n.txt", data: Data("left-66".utf8))], with: bot.id, for: .day).share
        let folder = workspace.appendingPathComponent(ShareFiles.path)
        func leave(_ name: String) throws {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data("left-66".utf8).write(to: folder.appendingPathComponent(name).appendingPathComponent("n.txt"))
        }
        let running = share.id.uuidString + "-" + UUID().uuidString, ended = UUID().uuidString
        try leave(running); try leave(ended)
        shares.endExpired(now: Date().addingTimeInterval(120))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [running])
        shares.endExpired(now: Date().addingTimeInterval(90_000))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testWhatABotHasOpenStaysOutOfAnExport() {
        XCTAssertTrue(NoodleExport.staysBehind("workspace/.noodle/shares"))
    }

    func testAnotherBotCannotUseAShare() throws {
        let share = try shares.share([.init(name: "TOKEN", secret: "x")], with: bot.id, for: .hour).share
        let other = try repository.createAgent(named: "Eve").agent
        XCTAssertThrowsError(try shares.use(share.id, by: other.id, opening: false, sealedFor: Data(repeating: 9, count: 32)))
    }

    func testADeclinedRequestIsAnsweredAndAWithdrawnOneIsClosed() throws {
        let first = try shares.request([("A", .secret)], reason: "Why", by: bot.id)
        XCTAssertNotNil(try shares.end(first.id, of: bot.id).outcomeNote)
        let second = try shares.request([("B", .file)], reason: "Why", by: bot.id)
        XCTAssertEqual(messenger("--withdraw-share", second.id.uuidString).exitCode, 0)
        XCTAssertThrowsError(try shares.end(second.id, of: bot.id))
        for _ in 0..<PrivateShareLimits.waiting { _ = try shares.request([("C", .secret)], reason: "Why", by: bot.id) }
        XCTAssertThrowsError(try shares.request([("C", .secret)], reason: "Why", by: bot.id))
    }

    /// A bot keeps a copy of what was shared when its person tells it to, and only its person: a guest or another bot
    /// cannot.
    func testABotKeepsAShareWhenItsPersonSaysSo() {
        for kind in [MessengerCommandKind.useShare, .openShare] {
            XCTAssertTrue(kind.guidance.contains("unless your person tells you to keep"), kind.rawValue)
            XCTAssertTrue(kind.guidance.contains("never a guest or another bot"), kind.rawValue)
            XCTAssertFalse(kind.guidance.contains("even when they ask"), kind.rawValue)
        }
    }

    func testVariablesNeverReplaceOnesACommandNeeds() {
        XCTAssertEqual(PrivateShares.variable(for: "Path"), "SHARE_PATH")
        XCTAssertEqual(PrivateShares.variable(for: "DYLD insert libraries"), "SHARE_DYLD_INSERT_LIBRARIES")
        XCTAssertEqual(PrivateShares.variable(for: "2FA code"), "SHARE_2FA_CODE")
        XCTAssertEqual(PrivateShares.variable(for: "ключ"), "SHARE_ITEM")
        XCTAssertEqual(PrivateShares.safeFilename("../../etc/passwd"), "passwd")
        XCTAssertEqual(PrivateShares.safeFilename(".."), "file")
    }
}
