// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class ProfileGroupsTests: XCTestCase {
    private struct Group: Identifiable {
        var id = UUID()
        let members: [UUID]
        let last: Date
        var archived: Date?
    }

    func testOnlyActiveGroupsWithTheBotCountAndReadTheirDates() {
        let bot = UUID(), other = UUID(), now = Date()
        let old = Group(members: [bot], last: now.addingTimeInterval(-30))
        let recent = Group(members: [other, bot], last: now)
        let archived = Group(members: [bot], last: now, archived: now)
        let unrelated = Group(members: [other], last: now)
        var read = Set<UUID>()
        let groups = ProfileGroups.list(for: bot, in: [old, archived, unrelated, recent], members: \.members,
                                    archivedAt: \.archived, lastMessageDate: { read.insert($0.id); return $0.last })
        XCTAssertEqual(groups.map(\.id), [recent.id, old.id])
        XCTAssertEqual(read, [recent.id, old.id])
    }

    func testEqualDatesHaveAStableOrder() {
        let bot = UUID(), now = Date()
        let a = Group(members: [bot], last: now), b = Group(members: [bot], last: now)
        func ids(_ groups: [Group]) -> [UUID] {
            ProfileGroups.list(for: bot, in: groups, members: \.members, archivedAt: \.archived, lastMessageDate: \.last).map(\.id)
        }
        XCTAssertEqual(ids([a, b]), ids([b, a]))
    }

    func testOneThroughThreeAppearWithoutOpeningTheList() {
        XCTAssertEqual((0...5).filter { ProfileGroups.showsInline(count: $0) }, [1, 2, 3])
    }
}
