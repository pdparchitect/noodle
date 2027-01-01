// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class LinkGroupArchiveTests: XCTestCase {
    private let deadline = Date(timeIntervalSince1970: 1_800_000_000)

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try LinkProtocol.decoder.decode(T.self, from: LinkProtocol.encoder.encode(value))
    }

    func testOldHubAndOmittedCommands() throws {
        let old = try LinkProtocol.decoder.decode(LinkStatus.self, from: Data(#"{"hubName":"Hub"}"#.utf8))
        XCTAssertNil(old.schedulesGroupArchive)
        var current = old
        current.schedulesGroupArchive = true
        XCTAssertEqual(try roundTrip(current).schedulesGroupArchive, true)
        let draft = LinkGroupDraft(name: "Room", botIDs: [UUID()])
        let data = try LinkProtocol.encoder.encode(draft)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(fields["archiveSchedule"])
        XCTAssertNil(fields["keptArchiveAt"])
        XCTAssertNil(fields["keptArchiveCleared"])
        let group = try roundTrip(LinkGroup(id: UUID(), draft: draft, createdAt: deadline))
        XCTAssertNil(group.archiveAt)
        XCTAssertNil(group.archiveWarningID)
        XCTAssertNil(group.draft.archiveSchedule)
    }

    func testScheduleCommandsAndResolvedReminder() throws {
        let commands: [LinkGroupArchiveSchedule] = [.never, .oneDay, .oneWeek, .at(deadline)]
        for command in commands {
            let draft = LinkGroupDraft(name: "Room", botIDs: [UUID()], archiveSchedule: command)
            XCTAssertEqual(try roundTrip(draft).archiveSchedule, command)
        }
        let group = LinkGroup(id: UUID(), draft: .init(name: "Room", botIDs: [UUID()]),
                              createdAt: deadline.addingTimeInterval(-86400), archiveAt: deadline, archiveWarningID: UUID())
        XCTAssertEqual(try roundTrip(group), group)
        XCTAssertNil(group.archivedAt)
        XCTAssertNil(group.draft.archiveSchedule)
    }

    func testKeptCopyRetainsItsDateAndClearingIsExplicit() throws {
        let copy = LinkGroupDraft(name: "Room", botIDs: [UUID()], keptAs: UUID(), keptArchiveAt: deadline)
        let returned = try roundTrip(LinkGroup(id: UUID(), draft: copy, createdAt: deadline.addingTimeInterval(-60)))
        XCTAssertEqual(returned.draft.keptArchiveAt, deadline)
        XCTAssertNil(returned.draft.archiveSchedule)
        XCTAssertNil(returned.draft.keptArchiveCleared)
        let clear = LinkGroupDraft(name: copy.name, botIDs: copy.botIDs, keptAs: copy.keptAs, keptArchiveCleared: true)
        XCTAssertEqual(try roundTrip(clear).keptArchiveCleared, true)
        XCTAssertNil(try roundTrip(clear).keptArchiveAt)
    }
}
