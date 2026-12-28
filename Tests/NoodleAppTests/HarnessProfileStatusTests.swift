// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore
@testable import NoodleRuntime

/// Hold each host reply until the test has performed the competing user action.
@MainActor private final class ProfileAccountReply: HarnessProfileAccount {
    var onAccount: (@MainActor (String) -> Void)?
    let answer = RoutingGate<HarnessAuthenticationStatus>()
    var challenge: (@MainActor (HarnessSignInChallenge) -> Void)?

    func status(for installation: HarnessInstallation) async throws -> HarnessAuthenticationStatus {
        try await answer.value()
    }

    func signIn(for installation: HarnessInstallation,
                onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws -> HarnessAuthenticationStatus {
        challenge = onChallenge
        return try await answer.value()
    }
}

@MainActor final class HarnessProfileStatusTests: XCTestCase {
    private let installation = HarnessInstallation(provider: .claudeCode, executablePath: "/fixture/claude")

    private func fixture(_ replies: [ProfileAccountReply]) throws -> (HarnessProfilesController, HarnessProfile) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var pending = replies
        let controller = HarnessProfilesController(store: HarnessProfileStore(root: root), signOut: { _ in }) { _ in
            guard !pending.isEmpty else { XCTFail("Unexpected request for account status"); return nil }
            return pending.removeFirst()
        }
        return (controller, try controller.create(provider: .claudeCode, named: "Work"))
    }

    /// Settings and a paused bot's sign-in sheet choose the same way for every login, the Default one included.
    func testSignInRouteFollowsTheLoginsHarnessAndBedrockSetup() throws {
        let (controller, work) = try fixture([])
        let complete = BedrockLogin(startURL: URL(string: "https://example.awsapps.com/start")!, ssoRegion: "eu-west-1",
                                    region: "eu-west-1", accountID: "111122223333", accountName: "Prod", roleName: "Bedrock")
        var unfinished = complete
        unfinished.accountID = nil
        let openCode = HarnessProfileStore.defaultRecord(.openCode), codex = HarnessProfileStore.defaultRecord(.codex)
        XCTAssertEqual(controller.signInRoute(work), .harness)
        XCTAssertEqual(controller.signInRoute(openCode), .openCode)
        try controller.setBedrock(unfinished, for: work)
        XCTAssertEqual(controller.signInRoute(work), .setUpBedrock)
        try controller.setBedrock(complete, for: openCode)
        XCTAssertEqual(controller.signInRoute(openCode), .harness)
        try controller.setBedrock(unfinished, for: codex)
        XCTAssertEqual(controller.signInRoute(codex), .setUpBedrock)
    }

    func testFallbackAsksAboutTheNamedProfileBeforeStoppingTheOriginalRuntime() async throws {
        let f = try RuntimeCoordinatorFixture(), reply = ProfileAccountReply()
        defer { f.cleanUp() }
        let profiles = HarnessProfilesController(store: f.repository.harnessProfiles, signOut: { _ in }) { _ in reply }
        let spare = try profiles.create(provider: .claudeCode, named: "Spare")
        let setup = HarnessSetupController(providers: [:], defaults: f.defaults)
        let agent = try f.agent(harness: .claudeCode)
        f.runtime.connectSignIns(setup: setup, profiles: profiles, repository: f.repository) { [agent] }
        f.runtime.harnesses.setUsageRetries(.init(provider: .claudeCode, profile: spare.id), on: true)
        let original = try f.start(agent)
        var notices: [String] = []
        f.runtime.onHarnessSwitch = { notices.append($1) }
        original.transition(.failed, failure: .usageLimit)
        await fulfillment(of: [reply.answer.entered], timeout: 3)
        f.runtime.reconcile(agents: [agent], repository: f.repository)
        XCTAssertEqual(original.stops, 0)
        XCTAssertTrue(notices.isEmpty)
        reply.answer.resolve(.success(.unauthenticated))
        try await f.clock.waitUntil { f.runtime.snapshot(for: agent.id).failure == .usageLimit }
        XCTAssertEqual(profiles.authentication[spare.id], .unauthenticated)
        XCTAssertEqual(f.factory.processes.count, 1)
        XCTAssertTrue(notices.isEmpty)
    }

    func testBotsRecoveringTogetherUseTheSameAvailableProfileBeforeCodex() async throws {
        let f = try RuntimeCoordinatorFixture()
        defer { f.cleanUp() }
        let first = ProfileAccountReply(), duplicate = ProfileAccountReply()
        duplicate.answer.resolve(.success(.authenticated))
        var probes = 0
        let profiles = HarnessProfilesController(store: f.repository.harnessProfiles) { _ in
            probes += 1
            return probes == 1 ? first : duplicate
        }
        let spare = try profiles.create(provider: .claudeCode, named: "Spare")
        let target = HarnessFallbackTarget(provider: .claudeCode, profile: spare.id)
        f.runtime.harnesses.setUsageRetries(target, on: true)
        f.runtime.harnesses.setFallbacks([.codex])
        f.runtime.harnesses.setFallback(on: true)
        var requests = 0
        f.runtime.checkSignIn = { [installation] login in
            guard login == target else { return true }
            requests += 1
            return await profiles.signedIn(spare.id, installation: installation)
        }
        let agents = try (1...7).map { try f.agent("Bot \($0)", harness: .claudeCode) }
        try f.start(agents[0]).transition(.failed, failure: .usageLimit)
        await fulfillment(of: [first.answer.entered], timeout: 3)
        for agent in agents.dropFirst() { try f.start(agent).transition(.failed, failure: .usageLimit) }
        try await f.clock.waitUntil { requests == agents.count }
        first.answer.resolve(.success(.authenticated))
        try await f.clock.waitUntil { f.factory.processes.count == 2 * agents.count }
        XCTAssertEqual(probes, 1)
        for agent in agents {
            XCTAssertEqual(f.runtime.runningLogin(for: agent, repository: f.repository), target)
        }
    }

    func testCancellingTheFirstBotDoesNotCancelAnotherBotsRetry() async throws {
        let shared = ProfileAccountReply()
        let (controller, profile) = try fixture([shared])
        let first = Task { await controller.signedIn(profile.id, installation: installation) }
        await fulfillment(of: [shared.answer.entered], timeout: 3)
        let joining = expectation(description: "Second bot asks for the same profile")
        let second = Task {
            joining.fulfill()
            return await controller.signedIn(profile.id, installation: installation)
        }
        await fulfillment(of: [joining], timeout: 3)
        first.cancel()
        shared.answer.resolve(.success(.authenticated))
        let cancelled = await first.value, active = await second.value
        XCTAssertNil(cancelled)
        XCTAssertEqual(active, true)
        XCTAssertEqual(controller.authentication[profile.id], .authenticated)
    }

    func testSettingsRefreshDoesNotDisplaceAnActiveRetryForTheSameInstallation() async throws {
        let first = ProfileAccountReply(), duplicate = ProfileAccountReply()
        let (controller, profile) = try fixture([first, duplicate])
        duplicate.answer.resolve(.success(.authenticated))
        let retry = Task { await controller.signedIn(profile.id, installation: installation) }
        await fulfillment(of: [first.answer.entered], timeout: 3)
        await controller.refresh(installation)
        first.answer.resolve(.success(.authenticated))
        let result = await retry.value
        XCTAssertEqual(result, true)
        XCTAssertEqual(controller.authentication[profile.id], .authenticated)
    }

    func testStatusStartedBeforeSignOutCannotRestoreLoginOrTellBotToRetry() async throws {
        let old = ProfileAccountReply(), fresh = ProfileAccountReply()
        let (controller, profile) = try fixture([old, fresh])
        let check = Task { await controller.signedIn(profile.id, installation: installation) }
        await fulfillment(of: [old.answer.entered], timeout: 3)
        let removed = expectation(description: "Sign-out finished")
        controller.signOut(profile) { removed.fulfill() }
        await fulfillment(of: [removed], timeout: 3)
        XCTAssertEqual(controller.authentication[profile.id], .unauthenticated)
        old.onAccount?("old-account")
        old.answer.resolve(.success(.authenticated))
        let obsolete = await check.value
        XCTAssertNil(obsolete)
        XCTAssertEqual(controller.authentication[profile.id], .unauthenticated)
        XCTAssertNil(controller.accounts[profile.id])

        // A genuine later login can still recover the bot.
        let retry = Task { await controller.signedIn(profile.id, installation: installation) }
        await fulfillment(of: [fresh.answer.entered], timeout: 3)
        fresh.onAccount?("new-account")
        fresh.answer.resolve(.success(.authenticated))
        let recovered = await retry.value
        XCTAssertEqual(recovered, true)
        XCTAssertEqual(controller.accounts[profile.id], "new-account")
    }

    func testOlderSettingsRefreshCannotOverwriteNewerRetryCheck() async throws {
        let old = ProfileAccountReply(), fresh = ProfileAccountReply()
        let (controller, profile) = try fixture([old, fresh])
        let refresh = Task { await controller.refresh(installation) }
        await fulfillment(of: [old.answer.entered], timeout: 3)
        let retry = Task { await controller.signedIn(profile.id, installation: installation) }
        await fulfillment(of: [fresh.answer.entered], timeout: 3)
        fresh.onAccount?("new-account")
        old.onAccount?("stale-account")
        fresh.answer.resolve(.success(.authenticated))
        let signedIn = await retry.value
        XCTAssertEqual(signedIn, true)
        XCTAssertEqual(controller.accounts[profile.id], "new-account")
        old.answer.resolve(.success(.unauthenticated))
        await refresh.value
        XCTAssertEqual(controller.authentication[profile.id], .authenticated)
        XCTAssertEqual(controller.accounts[profile.id], "new-account")
    }

    func testDeletedProfileIgnoresLateErrorAndOtherProfilesStillReportErrors() async throws {
        let old = ProfileAccountReply(), fresh = ProfileAccountReply()
        let (controller, deleted) = try fixture([old, fresh])
        let refresh = Task { await controller.refresh(installation) }
        await fulfillment(of: [old.answer.entered], timeout: 3)
        try controller.delete(deleted)
        old.answer.resolve(.failure(HarnessSetupError("stale error")))
        await refresh.value
        XCTAssertNil(controller.errors[deleted.id])
        let kept = try controller.create(provider: .claudeCode, named: "Kept")
        fresh.answer.resolve(.failure(HarnessSetupError("current error")))
        await controller.refresh(installation)
        XCTAssertEqual(controller.errors[kept.id], "current error")
    }

    func testFailedProfileCheckStopsShowingSignedInUntilConfirmedAgain() async throws {
        let first = ProfileAccountReply(), retry = ProfileAccountReply()
        let recovered = ProfileAccountReply(), refresh = ProfileAccountReply()
        let (controller, profile) = try fixture([first, retry, recovered, refresh])
        first.answer.resolve(.success(.authenticated))
        await controller.refresh(installation)
        XCTAssertEqual(controller.authentication[profile.id], .authenticated)

        retry.answer.resolve(.failure(HarnessSetupError("host unavailable")))
        let result = await controller.signedIn(profile.id, installation: installation)
        XCTAssertNil(result)
        XCTAssertNil(controller.authentication[profile.id])
        XCTAssertEqual(controller.errors[profile.id], "host unavailable")

        recovered.answer.resolve(.success(.authenticated))
        await controller.refresh(installation)
        XCTAssertEqual(controller.authentication[profile.id], .authenticated)
        XCTAssertNil(controller.errors[profile.id])

        refresh.answer.resolve(.failure(HarnessSetupError("status unavailable")))
        await controller.refresh(installation)
        XCTAssertNil(controller.authentication[profile.id])
        XCTAssertEqual(controller.errors[profile.id], "status unavailable")
    }

    func testLosingInstallationClearsConfirmedAccountAndDeletingProfileClearsExistingError() async throws {
        let signedIn = ProfileAccountReply(), failed = ProfileAccountReply()
        let (controller, profile) = try fixture([signedIn, failed])
        let refresh = Task { await controller.refresh(installation) }
        await fulfillment(of: [signedIn.answer.entered], timeout: 3)
        signedIn.onAccount?("confirmed-account")
        signedIn.answer.resolve(.success(.authenticated))
        await refresh.value
        XCTAssertEqual(controller.authentication[profile.id], .authenticated)
        XCTAssertEqual(controller.accounts[profile.id], "confirmed-account")
        await controller.refresh(.init(provider: .claudeCode, executablePath: nil))
        XCTAssertNil(controller.authentication[profile.id])
        XCTAssertNil(controller.accounts[profile.id])
        failed.answer.resolve(.failure(HarnessSetupError("host unavailable")))
        await controller.refresh(installation)
        XCTAssertEqual(controller.errors[profile.id], "host unavailable")
        try controller.delete(profile)
        XCTAssertNil(controller.errors[profile.id])
        XCTAssertNil(controller.profile(profile.id))
    }

    func testRemovingHarnessWhileStatusIsPendingLeavesItsLoginUnknown() async throws {
        let account = ProfileAccountReply()
        let (controller, profile) = try fixture([account])
        let refresh = Task { await controller.refresh(installation) }
        await fulfillment(of: [account.answer.entered], timeout: 3)
        await controller.refresh(.init(provider: .claudeCode, executablePath: nil))
        account.onAccount?("old-account")
        account.answer.resolve(.success(.authenticated))
        await refresh.value
        XCTAssertNil(controller.authentication[profile.id])
        XCTAssertNil(controller.accounts[profile.id])
    }

    func testUnavailableHarnessSupersedesTheEntirePendingSettingsRefresh() async throws {
        let account = ProfileAccountReply()
        let (controller, _) = try fixture([account])
        _ = try controller.create(provider: .claudeCode, named: "Second")
        let refresh = Task { await controller.refresh(installation) }
        await fulfillment(of: [account.answer.entered], timeout: 3)
        await controller.refresh(.init(provider: .claudeCode, executablePath: nil))
        account.answer.resolve(.success(.authenticated))
        await refresh.value
        XCTAssertTrue(controller.authentication.isEmpty)
        XCTAssertTrue(controller.errors.isEmpty)
        XCTAssertEqual(controller.profiles.count, 2)
    }

    func testCheckingProfileWithDifferentHarnessNeverQueriesTheHost() async throws {
        let (controller, profile) = try fixture([])
        let wrong = await controller.signedIn(profile.id, installation: .init(provider: .codex, executablePath: "/fixture/codex"))
        XCTAssertNil(wrong)
        XCTAssertNil(controller.authentication[profile.id])
    }

    func testCancelledCheckDiscardsSuccessfulHostReply() async throws {
        let account = ProfileAccountReply()
        let (controller, profile) = try fixture([account])
        let check = Task { await controller.signedIn(profile.id, installation: installation) }
        await fulfillment(of: [account.answer.entered], timeout: 3)
        check.cancel()
        account.answer.resolve(.success(.authenticated))
        let cancelled = await check.value
        XCTAssertNil(cancelled)
        XCTAssertNil(controller.authentication[profile.id])
    }

    func testConcurrentChecksOfDifferentProfilesBothReachTheirOwnBots() async throws {
        let first = ProfileAccountReply(), second = ProfileAccountReply()
        let (controller, work) = try fixture([first, second])
        let personal = try controller.create(provider: .claudeCode, named: "Personal")
        let workCheck = Task { await controller.signedIn(work.id, installation: installation) }
        await fulfillment(of: [first.answer.entered], timeout: 3)
        let personalCheck = Task { await controller.signedIn(personal.id, installation: installation) }
        await fulfillment(of: [second.answer.entered], timeout: 3)
        second.onAccount?("personal-account")
        second.answer.resolve(.success(.authenticated))
        let personalLogin = await personalCheck.value
        first.answer.resolve(.success(.unauthenticated))
        let workLogin = await workCheck.value
        XCTAssertEqual(personalLogin, true)
        XCTAssertEqual(workLogin, false)
        XCTAssertEqual(controller.accounts, [personal.id: "personal-account"])
        XCTAssertEqual(controller.authentication, [work.id: .unauthenticated, personal.id: .authenticated])
    }

    func testSignInPublishesAccountAndWakesOnlyTheSelectedProfile() async throws {
        let account = ProfileAccountReply()
        let (controller, profile) = try fixture([account])
        let signedIn = expectation(description: "The profile's bots can retry")
        controller.onSignedIn = { id in
            XCTAssertEqual(id, profile.id)
            XCTAssertEqual(controller.accounts[id], "chosen-account")
            signedIn.fulfill()
        }
        controller.signIn(profile, installation: installation)
        await fulfillment(of: [account.answer.entered], timeout: 3)
        let prompt = HarnessSignInChallenge(url: try XCTUnwrap(URL(string: "https://example.invalid/login")), code: "fixture")
        account.challenge?(prompt)
        XCTAssertEqual(controller.challenges[profile.id], prompt)
        account.onAccount?("chosen-account")
        account.answer.resolve(.success(.authenticated))
        await fulfillment(of: [signedIn], timeout: 3)
        XCTAssertEqual(controller.authentication[profile.id], .authenticated)
        XCTAssertNil(controller.challenges[profile.id])
        XCTAssertNil(controller.activity[profile.id])
    }
}
