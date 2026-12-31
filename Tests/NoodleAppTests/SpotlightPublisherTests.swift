// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import XCTest
@testable import Noodle

/// The bots and groups Spotlight finds, against an index of the test's own.
@MainActor final class SpotlightPublisherTests: XCTestCase {
    private var steps: [String] = []
    private var indexed: [String: NoodleConversationEntity] = [:]

    private func publisher() -> SpotlightPublisher {
        SpotlightPublisher(index: .init(
            add: { @MainActor in for entity in $0 { self.indexed[entity.id] = entity }; self.steps.append("add \($0.count)") },
            remove: { @MainActor in for id in $0 { self.indexed[id] = nil }; self.steps.append("remove \($0.count)") },
            removeAll: { @MainActor in self.indexed = [:]; self.steps.append("removeAll") }))
    }

    private func publish(_ store: NoodleStore, with publisher: SpotlightPublisher) async {
        publisher.publish(store.spotlightEntries)
        await publisher.updating?.value
    }

    func testBotsAndGroupsAreFoundByNameAndDescriptionButNotByWhatWasSaid() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        let group = try f.group()
        _ = try f.store.sendCommand("The secret is 9931", to: f.directA.id)
        XCTAssertTrue(f.store.updateAgent(f.a, name: "Blake", harnessIdentifier: HarnessProvider.codex.rawValue,
            modelIdentifier: nil, reasoningEffort: nil, avatarSymbolName: nil, avatarColorIndex: 0, avatarImageData: nil,
            publicDescription: "Head of contracts", backstory: "Backstory"), f.store.errorMessage ?? "")
        await publish(f.store, with: publisher())

        XCTAssertEqual(Set(indexed.keys), Set([f.directA.id, f.directB.id, group.id].map(\.uuidString)))
        let blake = try XCTUnwrap(indexed[f.directA.id.uuidString]).attributeSet
        XCTAssertEqual(blake.displayName, "Blake")
        XCTAssertEqual(blake.contentDescription, "Head of contracts")
        XCTAssertNotNil(blake.thumbnailData)
        XCTAssertFalse(blake.debugDescription.contains("9931"))
        let team = try XCTUnwrap(indexed[group.id.uuidString]).attributeSet
        XCTAssertTrue(try XCTUnwrap(team.keywords).contains("Blake"))
        XCTAssertNotNil(team.thumbnailData)
    }

    func testFailedUpdateRetriesTheLatestSnapshotAfterAPause() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        var now = ContinuousClock.now
        var names: [String] = []
        let publisher = SpotlightPublisher(index: .init(
            add: { @MainActor in
                self.steps.append("add")
                names = $0.map(\.name)
                if self.steps.count == 2 { throw CocoaError(.fileWriteUnknown) }
            },
            remove: { _ in XCTFail("A failed write requires a fresh index") },
            removeAll: { @MainActor in self.steps.append("removeAll") }), now: { now })
        await publish(f.store, with: publisher)
        await publish(f.store, with: publisher)
        XCTAssertEqual(steps, ["removeAll", "add"])
        XCTAssertTrue(f.store.setArchived(true, agentID: f.a.id))
        now += .seconds(29)
        await publish(f.store, with: publisher)
        XCTAssertEqual(steps.count, 2)
        now += .seconds(1)
        await publish(f.store, with: publisher)
        await publish(f.store, with: publisher)
        XCTAssertEqual(steps, ["removeAll", "add", "removeAll", "add"])
        XCTAssertEqual(names, [f.b.displayName])
    }

    func testOnlyWhatChangedIsIndexedAgainAndAnArchivedBotGoes() async throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        let publisher = publisher()
        await publish(f.store, with: publisher)
        XCTAssertEqual(steps, ["removeAll", "add 2"], "What an earlier launch left goes first")
        _ = try f.store.sendCommand("Hello", to: f.directA.id)
        await publish(f.store, with: publisher)
        XCTAssertEqual(steps.count, 2, "A message changes nothing Spotlight shows")
        XCTAssertTrue(f.store.updateAgent(f.a, name: "Blake", harnessIdentifier: HarnessProvider.codex.rawValue,
            modelIdentifier: nil, reasoningEffort: nil, avatarSymbolName: nil, avatarColorIndex: 0, avatarImageData: nil,
            publicDescription: "", backstory: "Backstory"), f.store.errorMessage ?? "")
        await publish(f.store, with: publisher)
        XCTAssertEqual(steps.last, "add 1")
        XCTAssertEqual(indexed[f.directA.id.uuidString]?.name, "Blake")
        XCTAssertTrue(f.store.setArchived(true, agentID: f.a.id))
        await publish(f.store, with: publisher)
        XCTAssertEqual(steps.last, "remove 1")
        XCTAssertEqual(Array(indexed.keys), [f.directB.id.uuidString])
    }
}
