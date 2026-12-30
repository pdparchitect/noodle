// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CloudKit
import Foundation
@testable import HubLink
import XCTest

@MainActor final class SpaceRecordsTests: XCTestCase {
    /// One record per space in the private database, its contents encrypted.
    func testASpaceRoundTripsThroughItsRecord() throws {
        let member = CustomSpace.Member(hub: "studio", id: UUID())
        let space = CustomSpace(name: "Work", members: [member, CustomSpace.Member(hub: nil, id: UUID())], pins: [member],
                                position: 2.5)
        let record = SpaceRecords.record(for: space, systemFields: nil)
        XCTAssertEqual(record.recordID, SpaceRecords.recordID(for: space.id))
        XCTAssertEqual(record.recordID.zoneID, SpaceRecords.zoneID)
        XCTAssertEqual(record.recordType, SpaceRecords.recordType)
        XCTAssertNil(record["name"])
        XCTAssertEqual(SpaceRecords.space(from: record), space)
        XCTAssertEqual(SpaceRecords.space(from: SpaceRecords.record(for: CustomSpace(name: "Home"), systemFields: nil))?.position, nil)

        // All has its pins and no name, so a version from before it was kept passes it over.
        let all = SpaceRecords.record(for: CustomSpace(id: CustomSpace.allID, name: "", pins: [member]), systemFields: nil)
        XCTAssertNil(all.encryptedValues["name"] as String?)
        XCTAssertEqual(all.recordType, SpaceRecords.recordType)
        XCTAssertEqual(SpaceRecords.space(from: all), CustomSpace(id: CustomSpace.allID, name: "", pins: [member]))
        // As versions before noodlets, computers and browsers could be pinned wrote it.
        let id = UUID()
        XCTAssertEqual(try JSONDecoder().decode(CustomSpace.Member.self, from: Data(#"{"hub":"studio","conversation":"\#(id)"}"#.utf8)),
                       CustomSpace.Member(hub: "studio", id: id))

        // Saved again over what iCloud last returned, so it is a change rather than a conflict.
        let fields = SpaceRecords.systemFields(of: record)
        var renamed = space
        renamed.name = "Projects"
        let again = SpaceRecords.record(for: renamed, systemFields: fields)
        XCTAssertEqual(again.recordID, record.recordID)
        XCTAssertEqual(SpaceRecords.space(from: again)?.name, "Projects")
    }
}
