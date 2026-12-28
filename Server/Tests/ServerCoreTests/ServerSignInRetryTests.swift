// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
@testable import NoodleRuntime
@testable import ServerCore
import XCTest

/// A bot paused for want of a login comes back by itself once someone signs in, as on the Mac: the server tells its
/// runtime how to ask whether a bot's login works now.
@MainActor final class ServerSignInRetryTests: XCTestCase {
    func testMissingNamedProfileCannotResumeOnTheDefaultLogin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("retry-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = try ServerConfiguration(yaml: "data: \(root.path)\nharnesses:\n  codex: { path: /missing-codex, profiles: [Work] }")
        let hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") })
        let repository = hub.repository
        let bot = try repository.createAgent(named: "Alfred", harnessIdentifier: "codex").agent
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        let login = try logins.login(.codex, profile: nil)
        try Data(#"{"tokens":{"access_token":"default"}}"#.utf8).write(to: logins.profiles.accountHome(login).appendingPathComponent("auth.json"))
        let check = try XCTUnwrap(hub.runtime.checkSignIn)
        let defaultStatus = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertNil(defaultStatus, "The default account has a file, but its harness could not verify it")

        let work = try logins.login(.codex, profile: "Work")
        try repository.updateAgentHarnessProfile(bot, profile: work.id)
        try repository.harnessProfiles.delete(work)
        let missingStatus = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertEqual(missingStatus, false)
    }

    func testAnInconclusiveCodexCheckCannotResumeABot() async throws {
        let root = URL(fileURLWithPath: "/tmp/sr-\(UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let configuration = try ServerConfiguration(yaml: "data: \(root.path)\nharnesses:\n  codex: /bin/sh\n")
        let hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") })
        let repository = WorkspaceRepository(rootURL: root)
        let bot = try repository.createAgent(named: "Alfred", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        let check = try XCTUnwrap(hub.runtime.checkSignIn, "The runtime can ask")

        let before = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertEqual(before, false)
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        let home = logins.profiles.accountHome(try logins.login(.codex, profile: nil))
        try Data("{}".utf8).write(to: home.appendingPathComponent("auth.json"))
        let after = try await check(XCTUnwrap(hub.runtime.runningLogin(for: bot, repository: hub.repository)))
        XCTAssertNil(after, "An unreadable account response cannot confirm a sign-in")
    }
}
