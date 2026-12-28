// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubWire
import XCTest

/// The Hub's admin actions, the same for its Settings, noodlectl and an admin's devices.
@MainActor final class HubAdministrationTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("administration-\(UUID().uuidString)")
    private var access: HubAccess!

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        access = HubAccess(url: root.appendingPathComponent("access.json"))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func hub() throws -> HubAdministration { try HubAdministration(access: access, link: nil, as: .hub) }

    private func refused(_ expected: String, _ body: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { XCTAssertEqual($0.localizedDescription, expected, file: file, line: line) }
    }

    func testAddingSomeoneAgainChangesNothingAndAKnownIDIsKept() throws {
        let id = UUID()
        let ada = try hub().add(HubPersonDraft(name: "Ada", isAdmin: true, id: id))
        XCTAssertEqual(ada.id, id)
        XCTAssertTrue(ada.isAdmin)
        XCTAssertEqual(try hub().add(HubPersonDraft(name: "ada", isAdmin: true, id: id)).id, id, "The same person, however typed")
        XCTAssertEqual(access.users.count, 1)
        refused("Ada is on this Hub already, with other settings; change them one at a time.") {
            try hub().add(HubPersonDraft(name: "Ada", isAdmin: false))
        }
        refused("Ada is on this Hub already, with other settings; change them one at a time.") {
            try hub().add(HubPersonDraft(name: "Ada", id: UUID()))
        }
    }

    func testPeopleAreFoundByIDOrByNameHoweverTyped() throws {
        let james = try hub().add(HubPersonDraft(name: "James’s Mum"))
        XCTAssertEqual(try hub().person("james's mum").id, james.id)
        XCTAssertEqual(try hub().person(james.id.uuidString).id, james.id)
        refused("There is nobody called Bea on this Hub.") { _ = try hub().person("Bea") }
        refused("That user is no longer on this Hub.") { _ = try hub().person(UUID().uuidString) }
    }

    func testRenamingKeepsTheirIDAndRefusesSomeoneElsesName() throws {
        let ada = try hub().add(HubPersonDraft(name: "Ada"))
        _ = try hub().add(HubPersonDraft(name: "Bea"))
        try hub().rename(ada, to: "Pete")
        XCTAssertEqual(try hub().person("pete").id, ada.id)
        refused("Bea is on this Hub already.") { try hub().rename(ada, to: "bea") }
    }

    func testOnlyTheHubMakesAdminsAndADevicesAdminManagesOnlyOthers() throws {
        let grace = try hub().add(HubPersonDraft(name: "Grace", isAdmin: true))
        let linus = try hub().add(HubPersonDraft(name: "Linus", isAdmin: true))
        let ada = try hub().add(HubPersonDraft(name: "Ada"))
        let device = try HubAdministration(access: access, link: nil, as: .admin(grace.id))

        refused("Only the Hub itself makes admins or unmakes them.") { try device.setAdmin(true, for: ada) }
        refused("Only the Hub itself makes admins.") { try device.add(HubPersonDraft(name: "Bea", isAdmin: true)) }
        refused("“Linus” is an admin. Admins are managed on the Hub itself.") { try device.setSuspended(true, for: linus) }
        refused("“Grace” is an admin. Admins are managed on the Hub itself.") { try device.remove(grace) }
        try device.setSuspended(true, for: ada)
        XCTAssertTrue(try hub().person("Ada").isSuspended)

        try hub().setAdmin(false, for: grace)
        refused("Only an admin of this Hub can do that.") { _ = try HubAdministration(access: access, link: nil, as: .admin(grace.id)) }
    }

    func testMovingSomeoneNamesThePlanHoweverTyped() throws {
        let family = try access.addPlan(named: "Family")
        let ada = try hub().add(HubPersonDraft(name: "Ada", plan: "family"))
        XCTAssertEqual(ada.plan, family.id)
        try hub().move(ada, toPlan: "Default")
        XCTAssertEqual(try hub().person("Ada").plan, HubPlan.defaultID)
        refused("There is no plan called Guests on this Hub.") { try hub().move(ada, toPlan: "Guests") }
        XCTAssertEqual(try hub().people().map(\.plan), ["Default"])
    }

    func testRemovingSomeoneTakesThemOff() throws {
        let ada = try hub().add(HubPersonDraft(name: "Ada"))
        try hub().remove(ada)
        XCTAssertTrue(try hub().people().isEmpty)
    }
}
