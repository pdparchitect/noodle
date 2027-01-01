// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

final class HubSearchTests: XCTestCase {
    let hub = "first/key="
    var bot = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Ada", provider: "test"), createdAt: Date())
    var group = LinkGroup(id: UUID(), draft: .init(name: "Work", botIDs: []), createdAt: Date())

    func items(_ key: String, name: String, library: [LibraryListing] = [], revisions: [UUID: String] = [:]) -> [HubSearchItem] {
        HubSearchItem.items(hub: key, hubName: name, bots: [bot], groups: [group], library: library, pictureRevisions: revisions)
    }

    func testHubKeysDisambiguateColdOpenAndLeavingOneHub() throws {
        let first = items(hub, name: "Home"), second = items("second", name: "Work")
        let index = HubSearchIndex(items: first + second + first, enabled: true)
        let changes = index.changes(from: nil)
        XCTAssertTrue(changes.removeAll)
        XCTAssertEqual(changes.updated.count, 4)
        let id = "\(hub)/\(bot.conversationID)"
        XCTAssertEqual(index[id]?.hubName, "Home")
        XCTAssertEqual(index[id]?.target, bot.conversationID)
        XCTAssertEqual(index["second/\(bot.conversationID)"]?.hubName, "Work")
        XCTAssertEqual(index["\(hub)/\(group.id)"]?.kind, .group)
        let remaining = HubSearchIndex(items: second, enabled: true)
        XCTAssertEqual(remaining.changes(from: index).removed, first.map(\.id).sorted())
        XCTAssertTrue(remaining.changes(from: index).updated.isEmpty)
        XCTAssertNil(remaining[id])
    }

    func testRenamePictureArchiveAndNoIncidentalChanges() {
        group.draft.botIDs = [bot.id]
        func index() -> HubSearchIndex { HubSearchIndex(items: items(hub, name: "Home"), enabled: true) }
        let original = index()
        bot.status = "Busy"
        bot.draft.backstory = "Private"
        bot.draft.publicDescription = "New text"
        XCTAssertEqual(original, index())
        group.draft.name = "Team"
        let renamed = index()
        XCTAssertEqual(renamed.changes(from: original).updated.map(\.name), ["Team"])
        XCTAssertTrue(renamed.changes(from: original).removed.isEmpty)
        bot.draft.avatarImageData = Data([1])
        let picture = index()
        XCTAssertEqual(picture.changes(from: renamed).updated.count, 2)
        bot.archivedAt = Date()
        group.archivedAt = Date()
        XCTAssertEqual(index().changes(from: picture).removed.count, 2)
        XCTAssertTrue(index().changes(from: picture).updated.isEmpty)
    }

    func testPrivateNoodletDeletionAndSettingsSwitch() throws {
        let id = bot.conversationID
        var library = [LibraryListing(id: id, kind: .noodlet, title: "Private", isPrivate: true, hub: hub),
                       .init(id: UUID(), kind: .browser, title: "Browser", hub: hub),
                       .init(id: UUID(), kind: .computer, title: "Computer", hub: hub),
                       .init(id: UUID(), kind: .noodlet, title: "Other", hub: "another")]
        func index(_ enabled: Bool, _ revision: String) -> HubSearchIndex {
            HubSearchIndex(items: items(hub, name: "Home", library: library, revisions: [id: revision]), enabled: enabled)
        }
        let initial = index(true, "1")
        XCTAssertEqual(initial.changes(from: nil).updated.count, 3)
        let key = "\(hub)/noodlet/\(id)"
        XCTAssertEqual(initial[key]?.name, "Private")
        XCTAssertEqual(index(true, "2").changes(from: initial).updated.map(\.id), [key])
        let off = index(false, "1")
        XCTAssertTrue(off.changes(from: initial).removeAll)
        XCTAssertTrue(off.changes(from: initial).updated.isEmpty)
        XCTAssertNil(off[key])
        XCTAssertEqual(initial.changes(from: off).updated.count, 3)
        library.removeAll()
        XCTAssertEqual(index(true, "1").changes(from: initial).removed, [key])
    }
}
