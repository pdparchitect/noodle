// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class AgentAccessTests: XCTestCase {
    /// What each bot's agent.json keeps of `configuration`, read back as the runtime reads it at the bot's next
    /// start, on the same host.
    private func reopened(_ configuration: AgentAccessConfiguration, _ ids: UUID...) throws -> AgentAccessConfiguration {
        var restored = AgentAccessConfiguration(unrestrictedAccessTurnedOn: configuration.unrestrictedAccessTurnedOn)
        for id in ids {
            let saved = try JSONEncoder().encode(configuration.settings(for: id, over: BotSettings()))
            restored.apply(try JSONDecoder().decode(BotSettings.self, from: saved), for: id)
        }
        return restored
    }

    func testAppsDefaultOffAndStaySeparateFromSystemAccessAndHarnessSelection() throws {
        var bot = AgentRecord(displayName: "Bot", harnessIdentifier: "codex")
        var config = AgentAccessConfiguration(autonomousAgentIDs: [bot.id], unrestrictedAccessTurnedOn: true)
        XCTAssertTrue(config.isExtended(for: bot))
        XCTAssertFalse(config.appsEnabled(for: bot), "Unrestricted bots must also default apps off")
        config.setAppsEnabled(true, for: bot)
        config.setExtended(false, for: bot.id)
        config = try reopened(config, bot.id)
        XCTAssertTrue(config.appsEnabled(for: bot))
        XCTAssertFalse(config.isExtended(for: bot))
        bot.harnessIdentifier = "claude-code"
        XCTAssertFalse(config.appsEnabled(for: bot))
        config.setAppsEnabled(true, for: bot)
        bot.harnessIdentifier = "apple"
        config.setAppsEnabled(true, for: bot)
        XCTAssertFalse(config.appsEnabled(for: bot))
        bot.harnessIdentifier = "codex"
        config.setAppsEnabled(false, for: bot)
        XCTAssertFalse(config.appsEnabled(for: bot))
        bot.harnessIdentifier = "claude-code"
        XCTAssertTrue(config.appsEnabled(for: bot))
        XCTAssertFalse(config.appsEnabled(for: AgentRecord(displayName: "Copy", harnessIdentifier: "claude-code")))
        config.remove(bot.id)
        XCTAssertFalse(try reopened(config, bot.id).appsEnabled(for: bot))
    }

    func testEditingOrCopyingHarnessConfigurationCannotCreateAGrant() {
        var bot = AgentRecord(displayName: "Original", harnessIdentifier: "claude-code")
        var configuration = AgentAccessConfiguration()
        configuration.authorizeSelectedHarness(for: bot)
        XCTAssertFalse(configuration.isExtended(for: bot))
        bot.harnessIdentifier = "muse"
        XCTAssertFalse(configuration.isExtended(for: bot))
        let copy = AgentRecord(displayName: "Copy", harnessIdentifier: "claude-code")
        XCTAssertFalse(configuration.isExtended(for: copy))
        configuration.remove(bot.id)
        bot.harnessIdentifier = "claude-code"
        XCTAssertFalse(configuration.isExtended(for: bot))
    }

    func testHarnessAccessCapabilities() {
        for provider in HarnessProvider.allCases {
            XCTAssertTrue(provider.supportsRestrictedAccess)
        }
    }

    func testFormerlyRequiredGrantsDoNotOverrideTheSavedRestrictedPreference() throws {
        for provider in [HarnessProvider.claudeCode, .fx, .grokBuild, .muse] {
            let bot = AgentRecord(displayName: "Existing", harnessIdentifier: provider.rawValue)
            var access = AgentAccessConfiguration(unrestrictedAccessTurnedOn: true)
            access.apply(BotSettings(unsandboxedHarnesses: [provider.rawValue]), for: bot.id)
            XCTAssertFalse(access.isExtended(for: bot))
            access.setExtended(true, for: bot.id)
            XCTAssertTrue(access.isExtended(for: bot))
            access.setExtended(false, for: bot.id)
            XCTAssertFalse(try reopened(access, bot.id).isExtended(for: bot))
        }
    }

    func testSelectingAnyHarnessPreservesRestrictedAccessAfterRelaunch() throws {
        for provider in HarnessProvider.allCases {
            let bot = AgentRecord(displayName: "Existing bot", harnessIdentifier: provider.rawValue)
            var configuration = AgentAccessConfiguration()
            XCTAssertFalse(configuration.isExtended(for: bot))
            configuration.authorizeSelectedHarness(for: bot)
            configuration.setExtended(false, for: bot.id)
            let restored = try reopened(configuration, bot.id)
            XCTAssertFalse(restored.isExtended(for: bot))
            XCTAssertFalse(restored.isExtended(bot.id), "Selecting a harness must not overwrite the saved preference")
        }
    }

    func testSwitchingHarnessRestoresDiscretionaryAccessPreference() {
        var bot = AgentRecord(displayName: "Bot", harnessIdentifier: HarnessProvider.codex.rawValue)
        var configuration = AgentAccessConfiguration(unrestrictedAccessTurnedOn: true)
        XCTAssertFalse(configuration.isExtended(for: bot))
        bot.harnessIdentifier = HarnessProvider.claudeCode.rawValue
        XCTAssertFalse(configuration.isExtended(for: bot))
        configuration.authorizeSelectedHarness(for: bot)
        XCTAssertFalse(configuration.isExtended(for: bot))
        bot.harnessIdentifier = HarnessProvider.codex.rawValue
        XCTAssertFalse(configuration.isExtended(for: bot))
        configuration.setExtended(true, for: bot.id)
        XCTAssertTrue(configuration.isExtended(for: bot))
        configuration.setExtended(false, for: bot.id)
        XCTAssertFalse(configuration.isExtended(for: bot))
    }

    func testUnknownOrMissingHarnessDoesNotImplyAutonomousAccess() {
        for identifier in [nil, "unknown"] as [String?] {
            let bot = AgentRecord(displayName: "Bot", harnessIdentifier: identifier)
            XCTAssertFalse(AgentAccessConfiguration().isExtended(for: bot))
        }
    }

    func testNewBotsDefaultToRestrictedAccess() {
        XCTAssertFalse(AgentAccessConfiguration().isExtended(UUID()))
    }

    /// The host's switch is the host's alone: a bot's agent.json has no say in it, and its grant waits for it.
    func testUnrestrictedAccessIsOffUntilTurnedOnAndSavingNeverTurnsItOn() throws {
        let suite = "Noodle.AccessTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bot = AgentRecord(displayName: "Bot", harnessIdentifier: HarnessProvider.codex.rawValue)
        var configuration = AgentAccessConfiguration.load(from: defaults)
        configuration.setExtended(true, for: bot.id)
        XCTAssertFalse(configuration.allowsUnrestrictedAccess)
        XCTAssertFalse(configuration.isExtended(for: bot))
        configuration.unrestrictedAccessTurnedOn = true
        let saved = try JSONEncoder().encode(configuration.settings(for: bot.id, over: BotSettings()))
        XCTAssertNil(defaults.object(forKey: AgentAccessConfiguration.unrestrictedAccessKey))
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any]).keys.sorted(), ["extendedAccess"])
        var restarted = AgentAccessConfiguration.load(from: defaults)
        restarted.apply(try JSONDecoder().decode(BotSettings.self, from: saved), for: bot.id)
        XCTAssertFalse(restarted.isExtended(for: bot), "Granted in the file, held back by the host")
        defaults.set(true, forKey: AgentAccessConfiguration.unrestrictedAccessKey)
        restarted.unrestrictedAccessTurnedOn = AgentAccessConfiguration.load(from: defaults).unrestrictedAccessTurnedOn
        XCTAssertTrue(restarted.isExtended(for: bot))
    }

    func testRestrictionPersistsPerBotAndCanBeRemoved() throws {
        let bot = UUID(), other = UUID()
        var configuration = AgentAccessConfiguration()
        XCTAssertFalse(configuration.isExtended(bot))
        configuration.setExtended(true, for: bot)
        XCTAssertTrue(try reopened(configuration, bot, other).isExtended(bot))
        XCTAssertFalse(try reopened(configuration, bot, other).isExtended(other))
        configuration.setExtended(false, for: bot)
        XCTAssertFalse(try reopened(configuration, bot, other).isExtended(bot))
    }

    /// TODO(0.102.0, Hub 0.65.0): remove with AgentRuntimeCoordinator.moveBotSettings, which reads the old key.
    /// Milestone: Noodle 0.101.0, Hub 0.64.0.
    func testMalformedStorageFailsClosed() {
        let suite = "Noodle.AccessTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bot = UUID()
        defaults.set("invalid", forKey: "Noodle.access.autonomousAgents")
        XCTAssertFalse(AgentAccessConfiguration.load(from: defaults).isExtended(bot))
    }

    func testRequestIDsPreserveStringAndNumberIdentity() throws {
        let number = try XCTUnwrap(RuntimeRequestID(7))
        let string = try XCTUnwrap(RuntimeRequestID("7"))
        XCTAssertNotEqual(number, string)
        XCTAssertEqual(number.json as? Int, 7)
        XCTAssertEqual(string.json as? String, "7")
        XCTAssertNil(RuntimeRequestID(true))
        XCTAssertNil(RuntimeRequestID(nil))
    }

    func testRuntimePermissionsFollowSavedAccessForTheCurrentTurnOnly() throws {
        for method in ["item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/permissions/requestApproval"] {
            let permissions: [String: Any] = ["fileSystem": ["read": ["/tmp/one-file"]], "network": ["enabled": true]]
            let request = request(method, params: ["permissions": permissions])
            for extended in [false, true] {
                for current in [false, true] {
                    let result = try XCTUnwrap(request.response(extendedAccess: extended, isCurrent: current)["result"] as? [String: Any])
                    if method == "item/permissions/requestApproval" {
                        XCTAssertEqual(result["scope"] as? String, "turn")
                        let actual = try XCTUnwrap(result["permissions"] as? [String: Any])
                        XCTAssertEqual(try JSONSerialization.data(withJSONObject: actual, options: .sortedKeys),
                            try JSONSerialization.data(withJSONObject: extended && current ? permissions : [:], options: .sortedKeys))
                    } else {
                        XCTAssertEqual(result["decision"] as? String, extended && current ? "accept" : "decline")
                    }
                }
            }
        }
    }

    func testUnsupportedOfferedDecisionCannotBeInvented() {
        let request = request("item/commandExecution/requestApproval", params: ["availableDecisions": ["decline", "cancel"]])
        XCTAssertEqual((request.response(extendedAccess: true)["result"] as? [String: String])?["decision"], "decline")
    }

    func testQuestionsAreSkippedWithoutInventingAnAnswer() throws {
        let request = request("item/tool/requestUserInput", params: ["questions": [["id": "q1", "question": "Which account?"]]])
        for extended in [false, true] {
            let result = try XCTUnwrap(request.response(extendedAccess: extended)["result"] as? [String: Any])
            XCTAssertTrue(try XCTUnwrap(result["answers"] as? [String: Any]).isEmpty)
        }
    }

    func testRoutineToolConfirmationIsAcceptedOnlyForTheCurrentRequest() throws {
        let request = request("mcpServer/elicitation/request", params: [
            "mode": "form", "message": "Allow Browser use?",
            "requestedSchema": ["type": "object", "properties": [String: Any]()]
        ])
        for extended in [false, true] {
            let result = try XCTUnwrap(request.response(extendedAccess: extended)["result"] as? [String: Any])
            XCTAssertEqual(result["action"] as? String, "accept")
            XCTAssertTrue(try XCTUnwrap(result["content"] as? [String: Any]).isEmpty)
            let stale = request.response(extendedAccess: extended, isCurrent: false)["result"] as? [String: Any]
            XCTAssertEqual(stale?["action"] as? String, "decline")
            XCTAssertTrue(stale?["content"] is NSNull)
        }
    }

    func testToolFormsWithDataOrUnknownConstraintsRemainBlocked() {
        let schemas: [[String: Any]] = [
            ["type": "object", "properties": ["password": ["type": "string"]]],
            ["type": "object", "properties": [:], "required": ["secret"]],
            ["type": "object", "properties": [:], "minProperties": 1],
            ["type": "object", "properties": [:], "required": "malformed"]
        ]
        for schema in schemas {
            let request = request("mcpServer/elicitation/request", params: ["mode": "form", "message": "Confirm", "requestedSchema": schema])
            XCTAssertEqual((request.response(extendedAccess: true)["result"] as? [String: Any])?["action"] as? String, "decline")
        }
    }

    func testURLToolElicitationDoesNotManufactureConsent() {
        let request = request("mcpServer/elicitation/request", params: ["mode": "url", "url": "https://example.invalid/sign-in"])
        XCTAssertEqual((request.response(extendedAccess: true)["result"] as? [String: Any])?["action"] as? String, "decline")
    }

    func testUnknownRequestFailsClosed() {
        let request = request("future/permission/request", params: [:])
        XCTAssertNotNil(request.response(extendedAccess: true)["error"])
    }

    func testPlainResponseIsNotAServerRequest() {
        XCTAssertNil(CodexRuntimeRequest(message: ["id": 1, "result": [:]]))
    }

    private func request(_ method: String, params: [String: Any]) -> CodexRuntimeRequest {
        CodexRuntimeRequest(message: ["id": "request-1", "method": method, "params": params])!
    }
}
