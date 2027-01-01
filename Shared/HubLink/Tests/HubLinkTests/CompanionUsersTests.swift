// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

final class CompanionUsersTests: XCTestCase {
    func testAssignments() {
        let ids = (0..<5).map { _ in UUID() }
        let names = Dictionary(uniqueKeysWithValues: zip(ids, ["Ada", "Theo", "Silas", "James", "Amelia"]))
        func users(_ ids: [UUID], editing: UUID? = nil) -> CompanionUsers {
            CompanionUsers(botIDs: ids, editing: editing) { names[$0] }
        }
        for count in 0...5 {
            let row = users(Array(ids.prefix(count)))
            XCTAssertEqual(row.pictureIDs, Array(ids.prefix(min(3, count))))
            XCTAssertEqual(row.otherCount, max(0, count - 3))
            XCTAssertEqual(row.names.count, count)
        }
        XCTAssertNil(users([]).usage)
        XCTAssertEqual(users([ids[0]]).usage, "Used by Ada")
        XCTAssertEqual(users(ids, editing: ids[4]).pictureIDs, [ids[4], ids[0], ids[1]])
        let unknown = UUID()
        let mixed = users([unknown, ids[0], ids[0], ids[1], ids[2], ids[3]], editing: ids[4])
        XCTAssertEqual(mixed.pictureIDs, Array(ids.prefix(3)))
        XCTAssertEqual(mixed.otherCount, 2)
        XCTAssertEqual(mixed.unknownCount, 1)
        XCTAssertEqual(mixed.names, ["Ada", "Theo", "Silas", "James"])
        XCTAssertEqual(users([unknown]).usage, "Used by one bot")
        XCTAssertEqual(users([unknown, ids[0]]).usage, "Used by Ada and one other bot")
    }
}
