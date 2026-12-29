// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import NoodleCore
@testable import ServerCore
import XCTest

/// The file is what the server's users and plans are: starting makes the Hub's records match it.
@MainActor final class ServerAccessTests: XCTestCase {
    private var root: URL!
    private var profiles: HarnessProfileStore { HarnessProfileStore(root: root) }

    private func access() -> HubAccess {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
        return HubAccess(url: root.appendingPathComponent("access.json"))
    }

    private func apply(_ configuration: ServerConfiguration, to access: HubAccess) throws {
        try ServerAccess.apply(configuration, to: access, profiles: profiles)
    }

    private let first = """
    plans:
      Family:
        harnesses: [claude-code, codex]
        models:
          claude-code: [sonnet]
        tokens:
          limit: 1000
          per: day
      Guests:
        harnesses: [codex]
    """

    func testStartingGivesTheHubTheFilesPlans() throws {
        let access = access()
        try apply(try ServerConfiguration(yaml: first), to: access)

        let family = try XCTUnwrap(access.plans.first { $0.name == "Family" })
        let claude = HubHarness(provider: .claudeCode, profile: nil), codex = HubHarness(provider: .codex, profile: nil)
        XCTAssertEqual(family.harnesses, [claude, codex])
        XCTAssertEqual(family.models, [claude: ["sonnet"]])
        XCTAssertEqual(family.tokenLimit, TokenLimit(tokens: 1000, length: 1, unit: .days))
        let guests = try XCTUnwrap(access.plans.first { $0.name == "Guests" })
        XCTAssertEqual(guests.harnesses, [codex])
        XCTAssertNil(guests.tokenLimit)
        XCTAssertTrue(access.users.isEmpty, "People are added with noodlectl, not the file")
    }

    /// Editing the file and starting again changes the same plans, and a plan left out is gone, its people moving
    /// to Default. People noodlectl added are left as they are: the file does not know them.
    func testStartingAgainFollowsTheEditedFile() throws {
        let access = access()
        try apply(try ServerConfiguration(yaml: first), to: access)
        let administration = try HubAdministration(access: access, link: nil, as: .hub)
        let ada = try administration.add(HubPersonDraft(name: "Ada", plan: "Family", isAdmin: true))
        let bob = try administration.add(HubPersonDraft(name: "Bob", plan: "Guests"))

        try apply(try ServerConfiguration(yaml: """
        plans:
          Family:
            harnesses: [codex]
        """), to: access)

        let family = try XCTUnwrap(access.plans.first { $0.name == "Family" })
        XCTAssertEqual(family.harnesses, [HubHarness(provider: .codex, profile: nil)])
        XCTAssertEqual(family.models, [:])
        XCTAssertNil(family.tokenLimit)
        XCTAssertNil(access.plans.first { $0.name == "Guests" })
        XCTAssertEqual(access.plans.count, 2, "only Default and Family")

        let adaNow = try XCTUnwrap(access.users.first { $0.id == ada.id })
        XCTAssertTrue(adaNow.isAdmin)
        XCTAssertFalse(adaNow.isSuspended)
        XCTAssertEqual(adaNow.plan, family.id)
        let bobNow = try XCTUnwrap(access.users.first { $0.id == bob.id })
        XCTAssertFalse(bobNow.isSuspended, "Nobody is suspended for not being in the file")
        XCTAssertEqual(bobNow.plan, HubPlan.defaultID, "Guests went, so Bob is on Default")
    }

    /// A plan's computers in the file are the Hub plan's: how many each person keeps and which kinds they make.
    func testPlansKeepTheComputersInTheFile() throws {
        let access = access()
        try apply(ServerConfiguration(yaml: """
        plans:
          Family:
            computers:
              limit: 2
              types: [windows, shell]
          Guests: {}
        """), to: access)
        let family = try XCTUnwrap(access.plans.first { $0.name == "Family" })
        XCTAssertEqual(family.computerLimit, 2)
        XCTAssertEqual(family.computerTypes, ["windows", "shell"])
        let guests = try XCTUnwrap(access.plans.first { $0.name == "Guests" })
        XCTAssertNil(guests.computerLimit)
        XCTAssertNil(guests.computerTypes)
        try apply(ServerConfiguration(yaml: "plans:\n  Family: {}\n  Guests: {}\n"), to: access)
        XCTAssertNil(access.plans.first { $0.name == "Family" }?.computerLimit, "Taken out of the file, the limit goes")
        XCTAssertNil(access.plans.first { $0.name == "Family" }?.computerTypes)
    }

    /// Who may run noodlets on the server is as the file says at every start, for everyone and for each plan.
    func testRunningNoodletsHereFollowsTheFile() throws {
        let access = access()
        func family() throws -> HubPlan { try XCTUnwrap(access.plans.first { $0.name == "Family" }) }
        try apply(ServerConfiguration(yaml: "applets:\n  run-on-hub: false\nplans:\n  Family:\n    applets:\n      run-on-hub: false\n"), to: access)
        XCTAssertFalse(access.streamsNoodlets)
        XCTAssertFalse(try family().streamsNoodlets)
        try apply(ServerConfiguration(yaml: "applets: {}\nplans:\n  Family: {}\n"), to: access)
        XCTAssertTrue(access.streamsNoodlets, "Taken out of the file, it is allowed again")
        XCTAssertTrue(try family().streamsNoodlets)
    }

    /// Whether the server and each plan include computers and noodlets is as the file says at every start.
    func testAPlansBrowserLimitFollowsTheFile() throws {
        let access = access()
        func guests() throws -> HubPlan { try XCTUnwrap(access.plans.first { $0.name == "Guests" }) }
        try apply(ServerConfiguration(yaml: "browsers: {}\nplans:\n  Guests:\n    browsers:\n      limit: 2\n"), to: access)
        XCTAssertEqual(try guests().browserLimit, 2)
        try apply(ServerConfiguration(yaml: "browsers: {}\nplans:\n  Guests: {}\n"), to: access)
        XCTAssertNil(try guests().browserLimit, "Taken out of the file, any number")
    }

    func testComputersBrowsersAndNoodletsFollowTheFile() throws {
        let access = access()
        func family() throws -> HubPlan { try XCTUnwrap(access.plans.first { $0.name == "Family" }) }
        try apply(ServerConfiguration(yaml: """
        computers:
          enabled: false
        browsers:
          enabled: false
        applets:
          enabled: false
        plans:
          Family:
            computers:
              enabled: false
            browsers:
              enabled: false
            applets:
              enabled: false
        """), to: access)
        XCTAssertFalse(access.offersComputers)
        XCTAssertFalse(access.offersBrowsers)
        XCTAssertFalse(try family().offersBrowsers)
        XCTAssertFalse(access.offersNoodlets)
        XCTAssertFalse(try family().offersComputers)
        XCTAssertFalse(try family().offersNoodlets)
        try apply(ServerConfiguration(yaml: "computers: {}\nbrowsers: {}\napplets: {}\nplans:\n  Family: {}\n"), to: access)
        XCTAssertTrue(access.offersComputers, "Taken out of the file, they are back")
        XCTAssertTrue(access.offersBrowsers)
        XCTAssertTrue(try family().offersBrowsers)
        XCTAssertTrue(access.offersNoodlets)
        XCTAssertTrue(try family().offersComputers)
        XCTAssertTrue(try family().offersNoodlets)
    }

    func testTheDefaultPlanIsSetByItsName() throws {
        let access = access()
        try apply(try ServerConfiguration(yaml: "plans:\n  Default:\n    harnesses: [codex]\n"), to: access)
        let plan = try XCTUnwrap(access.plans.first(where: \.isDefault))
        XCTAssertEqual(plan.harnesses, [HubHarness(provider: .codex, profile: nil)])
    }

    /// Starting with the file unchanged changes nothing.
    func testStartingTwiceChangesNothing() throws {
        let access = access()
        let configuration = try ServerConfiguration(yaml: first)
        try apply(configuration, to: access)
        let (plans, users) = (access.plans, access.users)
        try apply(configuration, to: access)
        XCTAssertEqual(access.plans, plans)
        XCTAssertEqual(access.users, users)
    }

    /// Each profile in the file is one of the Hub's harness profiles, with its own login, and plans lend
    /// it by name; starting again keeps the same profile, so its login stays signed in.
    func testPlansLendTheProfilesInTheFile() throws {
        let access = access()
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code:
            path: /opt/claude
            profiles: [Work, Family]
        plans:
          Family:
            harnesses: [claude-code, claude-code/Family]
            models:
              claude-code: [sonnet]
        """)
        try apply(configuration, to: access)
        let made = try profiles.load()
        XCTAssertEqual(Set(made.map(\.displayName)), ["Work", "Family"])
        XCTAssertEqual(Set(made.map(\.provider)), [.claudeCode])
        let family = try XCTUnwrap(made.first { $0.displayName == "Family" })
        let plan = try XCTUnwrap(access.plans.first { $0.name == "Family" })
        let own = HubHarness(provider: .claudeCode, profile: nil), lent = HubHarness(provider: .claudeCode, profile: family.id)
        XCTAssertEqual(plan.harnesses, [own, lent])
        XCTAssertEqual(plan.models, [own: ["sonnet"], lent: ["sonnet"]])

        try apply(configuration, to: access)
        XCTAssertEqual(try profiles.load(), made)
    }
}
