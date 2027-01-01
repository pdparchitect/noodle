// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodletRuntime

/// A Hub's noodlet asks once on each device for what it declares, and keeps the answer until
/// the person takes it back.
final class GrantsTests: XCTestCase {
    private func grants() -> NoodletGrants {
        let suite = "NoodletGrants." + UUID().uuidString
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return NoodletGrants(defaults: UserDefaults(suiteName: suite)!)
    }

    private func manifest(_ permissions: [String]?) -> NoodletManifest {
        var manifest = NoodletManifest(title: "Remote")
        manifest.permissions = permissions
        return manifest
    }

    func testANoodletThatDeclaresNothingIsNeverAsked() {
        XCTAssertFalse(grants().needsAsking(manifest(nil), id: UUID()))
        XCTAssertFalse(grants().needsAsking(manifest([]), id: UUID()))
    }

    func testAllowedOnceItIsNotAskedAgainUntilTakenBack() {
        let grants = grants(), id = UUID()
        XCTAssertTrue(grants.needsAsking(manifest(["local-network"]), id: id))
        grants.allow(manifest(["local-network"]), id: id)
        XCTAssertFalse(grants.needsAsking(manifest(["local-network"]), id: id))
        XCTAssertEqual(grants.all, [NoodletGrants.Grant(id: id, title: "Remote", permissions: ["local-network"])])
        grants.revoke(id)
        XCTAssertTrue(grants.needsAsking(manifest(["local-network"]), id: id))
        XCTAssertEqual(grants.all, [])
    }

    /// A new version that asks for more asks again, for all of it.
    func testAskingForMoreAsksAgain() {
        let grants = grants(), id = UUID()
        grants.allow(manifest(["camera"]), id: id)
        XCTAssertTrue(grants.needsAsking(manifest(["camera", "local-network"]), id: id))
        XCTAssertTrue(grants.needsAsking(manifest(["camera"]), id: UUID()), "each noodlet is asked for itself")
    }

    func testSharedCopyConsentBelongsToOnePerson() {
        let suite = "NoodletGrants." + UUID().uuidString
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!, id = UUID()
        let first = NoodletGrants(defaults: defaults, person: UUID())
        let second = NoodletGrants(defaults: defaults, person: UUID())
        first.allow(manifest(["camera"]), id: id)
        XCTAssertFalse(first.needsAsking(manifest(["camera"]), id: id))
        XCTAssertTrue(first.needsAsking(manifest(["camera", "local-network"]), id: id))
        XCTAssertTrue(second.needsAsking(manifest(["camera"]), id: id))
        XCTAssertTrue(NoodletGrants(defaults: defaults).needsAsking(manifest(["camera"]), id: id))
    }

    func testSettingsCanRemoveOneOfTwoCameraGrantsForTheSameCopy() {
        let suite = "NoodletGrants." + UUID().uuidString
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!, id = UUID(), personB = UUID()
        let first = NoodletGrants(defaults: defaults, person: UUID())
        let second = NoodletGrants(defaults: defaults, person: personB)
        let camera = manifest(["camera"])
        first.allow(camera, id: id)
        second.allow(camera, id: id)
        second.allow(camera, id: id)
        let rows = NoodletGrants(defaults: defaults).all
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(Set(rows.map(\.scope)).count, 2)
        XCTAssertFalse(first.needsAsking(camera, id: id))
        XCTAssertFalse(second.needsAsking(camera, id: id))
        second.revoke(id)
        XCTAssertTrue(second.needsAsking(camera, id: id))
        XCTAssertFalse(first.needsAsking(camera, id: id))
        XCTAssertEqual(first.all, rows.filter { $0.person != personB })
    }

    func testOnlyExplicitDeviceCleanupRevokesEveryAccountForOneID() {
        let suite = "NoodletGrants." + UUID().uuidString
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!, id = UUID(), other = UUID()
        let legacy = NoodletGrants(defaults: defaults)
        let shared = NoodletGrants(defaults: defaults, person: UUID())
        let camera = manifest(["camera"])
        legacy.allow(camera, id: id)
        shared.allow(camera, id: id)
        shared.allow(camera, id: other)
        legacy.revoke(id)
        XCTAssertFalse(shared.needsAsking(camera, id: id))
        legacy.allow(camera, id: id)
        legacy.revokeForEveryone(id)
        XCTAssertEqual(shared.all.map(\.id), [other])
    }

    func testTheQuestionAndRefusalNameWhatItWants() {
        XCTAssertEqual(NoodletGrants.question(manifest(["local-network", "camera"])),
                       "“Remote” would like to use the camera and devices on your local network.")
        XCTAssertEqual(NoodletGrants.refusal(manifest(["local-network"])),
                       "Permission was not given to use devices on your local network.")
        XCTAssertEqual(NoodletManifest.permissionTitles["local-network"], "Local Network")
    }
}
