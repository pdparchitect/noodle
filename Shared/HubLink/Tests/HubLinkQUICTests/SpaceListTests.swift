// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import XCTest

/// The spaces a person makes, which every device shows the same, kept in one file per device.
@MainActor final class SpaceListTests: XCTestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("SpaceListTests-\(UUID())/spaces.json")

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    func testFailedSaveLeavesThePreviousSpacesInPlace() async throws {
        let original = try SpaceList(file: file).add(named: "Work")
        let list = SpaceList(file: file) { _, destination in
            XCTAssertEqual(destination, self.file)
            throw CocoaError(.fileWriteNoPermission)
        }
        XCTAssertThrowsError(try list.rename(original.id, to: "Other"))
        XCTAssertEqual(list.spaces, [original])
        XCTAssertEqual(SpaceList(file: file).spaces, [original])
    }

    func testSpacesKeepTheirMembersAndPinsInOrder() async throws {
        let list = SpaceList(file: file)
        XCTAssertTrue(list.spaces.isEmpty)
        let work = try list.add(named: "  Work ")
        XCTAssertEqual(work.name, "Work")
        let scout = CustomSpace.Member(hub: "studio", id: UUID())
        let atlas = CustomSpace.Member(hub: nil, id: UUID())

        try list.setMember(true, scout, of: work.id)
        try list.setMember(true, atlas, of: work.id)
        try list.setMember(true, scout, of: work.id)
        XCTAssertEqual(list.space(work.id)?.members, [scout, atlas])

        try list.setPinned(true, atlas, in: work.id)
        try list.setPinned(true, scout, in: work.id)
        XCTAssertEqual(list.space(work.id)?.pins, [atlas, scout])
        try list.rename(work.id, to: "Projects")

        // Leaving a space drops its pin there too.
        try list.setMember(false, atlas, of: work.id)
        XCTAssertEqual(list.space(work.id)?.members, [scout])
        XCTAssertEqual(list.space(work.id)?.pins, [scout])

        let again = SpaceList(file: file)
        XCTAssertEqual(again.spaces, [CustomSpace(id: work.id, name: "Projects", members: [scout], pins: [scout], position: 1)])
        try again.delete(work.id)
        XCTAssertTrue(SpaceList(file: file).spaces.isEmpty)
    }

    func testPinsAreArrangedAmongThoseOutOfReach() throws {
        let list = SpaceList(file: file)
        let work = try list.add(named: "Work")
        let members = (0..<3).map { CustomSpace.Member(hub: "studio-\($0)", id: UUID()) }
        for member in members {
            try list.setMember(true, member, of: work.id)
            try list.setPinned(true, member, in: work.id)
        }
        var saved: [UUID] = []
        list.onChange = { changed, _ in saved = changed }

        // The middle one's Hub is out of reach, so it is not shown.
        try list.arrangePins([members[2], members[0]], in: work.id)

        XCTAssertEqual(list.space(work.id)?.pins, [members[2], members[1], members[0]])
        XCTAssertEqual(saved, [work.id])
        XCTAssertEqual(SpaceList(file: file).space(work.id)?.pins, [members[2], members[1], members[0]])
    }

    /// A computer, browser or noodlet is pinned beside the bots, though only bots and groups are members.
    func testWhatIsInTheLibraryIsPinnedBesideTheBots() throws {
        let list = SpaceList(file: file)
        let work = try list.add(named: "Work")
        let computer = CustomSpace.Member(hub: "studio", id: UUID())
        try list.setPinned(true, computer, in: work.id)
        XCTAssertEqual(list.space(work.id)?.pins, [computer])
        XCTAssertEqual(list.space(work.id)?.members, [])
    }

    /// All shows what this device had pinned until its pins are changed on any device, and is never listed as a space.
    func testAllKeepsPinsOfItsOwnBesideTheSpaces() throws {
        let list = SpaceList(file: file)
        let bot = CustomSpace.Member(hub: "studio", id: UUID()), noodlet = CustomSpace.Member(hub: "studio", id: UUID())
        list.firstPins = { [bot] }
        var sent: [[UUID]] = []
        list.onChange = { saved, _ in sent.append(saved) }
        XCTAssertEqual(list.space(CustomSpace.allID)?.pins, [bot])
        XCTAssertEqual(list.kept, [])

        try list.setPinned(true, noodlet, in: CustomSpace.allID)
        try list.arrangePins([noodlet, bot], in: CustomSpace.allID)
        let work = try list.add(named: "Work"), home = try list.add(named: "Home")
        try list.move(fromOffsets: [1], toOffset: 0)
        XCTAssertEqual(list.spaces.map(\.id), [home.id, work.id])
        XCTAssertEqual(sent.prefix(2), [[CustomSpace.allID], [CustomSpace.allID]])

        let again = SpaceList(file: file)
        XCTAssertEqual(again.space(CustomSpace.allID)?.pins, [noodlet, bot])
        XCTAssertEqual(again.spaces.map(\.name), ["Home", "Work"])
        // Unpinning the last one leaves none, not the first ones again.
        again.firstPins = { [bot] }
        try again.setPinned(false, noodlet, in: CustomSpace.allID)
        try again.setPinned(false, bot, in: CustomSpace.allID)
        XCTAssertEqual(again.space(CustomSpace.allID)?.pins, [])
    }

    /// Each device had pins of its own in All: the first time they meet none is lost, and from then on the last change wins.
    func testTheFirstPinsFromAnotherDeviceJoinThisOnes() {
        let list = SpaceList(file: file)
        let shared = CustomSpace.Member(hub: "studio", id: UUID()), here = CustomSpace.Member(hub: "studio", id: UUID())
        let there = CustomSpace.Member(hub: "home", id: UUID())
        list.firstPins = { [here, shared] }
        var sent: [[UUID]] = []
        list.onChange = { saved, _ in sent.append(saved) }
        func all(_ pins: [CustomSpace.Member]) -> CustomSpace { CustomSpace(id: CustomSpace.allID, name: "", pins: pins) }

        list.applyRemote(saved: [all([there, shared])], deleted: [])
        XCTAssertEqual(list.space(CustomSpace.allID)?.pins, [there, shared, here])
        XCTAssertEqual(sent, [[CustomSpace.allID]])

        list.applyRemote(saved: [all([shared])], deleted: [])
        XCTAssertEqual(list.space(CustomSpace.allID)?.pins, [shared])
        XCTAssertEqual(sent.count, 1)
    }

    /// Edits made here are handed on for iCloud; those from iCloud are kept without being sent back.
    func testEditsHereAreSentOnAndThoseFromOtherDevicesAreNot() async throws {
        let list = SpaceList(file: file)
        var sent: [([UUID], [UUID])] = []
        list.onChange = { sent.append(($0, $1)) }
        let work = try list.add(named: "Work")
        try list.rename(work.id, to: "Projects")
        try list.delete(work.id)
        XCTAssertEqual(sent.map(\.0), [[work.id], [work.id], []])
        XCTAssertEqual(sent.map(\.1), [[], [], [work.id]])

        sent = []
        let home = CustomSpace(name: "Home", members: [CustomSpace.Member(hub: "studio", id: UUID())])
        let errands = CustomSpace(name: "errands")
        list.applyRemote(saved: [home, errands], deleted: [])
        // By name, the same on every device.
        XCTAssertEqual(list.spaces, [errands, home])
        var renamed = home
        renamed.name = "Family"
        list.applyRemote(saved: [renamed], deleted: [errands.id])
        XCTAssertEqual(list.spaces, [renamed])
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(SpaceList(file: file).spaces, [renamed])
    }

    /// The person's own order, the same on every device: new spaces go last, and a move sends only the space moved.
    func testSpacesKeepThePersonsOrder() async throws {
        let list = SpaceList(file: file)
        let work = try list.add(named: "Work")
        let home = try list.add(named: "Home")
        let errands = try list.add(named: "Errands")
        XCTAssertEqual(list.spaces.map(\.name), ["Work", "Home", "Errands"])

        var sent: [[UUID]] = []
        list.onChange = { saved, _ in sent.append(saved) }
        try list.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(list.spaces.map(\.name), ["Errands", "Work", "Home"])
        try list.move(fromOffsets: IndexSet(integer: 1), toOffset: 3)
        XCTAssertEqual(list.spaces.map(\.name), ["Errands", "Home", "Work"])
        XCTAssertEqual(sent, [[errands.id], [work.id]])
        XCTAssertEqual(SpaceList(file: file).spaces.map(\.id), [errands.id, home.id, work.id])

        // Another device's move arrives as that space's new place.
        var moved = try XCTUnwrap(list.space(work.id))
        moved.position = -1
        list.applyRemote(saved: [moved], deleted: [])
        XCTAssertEqual(list.spaces.map(\.name), ["Work", "Errands", "Home"])
    }

    /// Spaces from before there was an order come first, by name, and are all given places once one is moved.
    func testSpacesWithoutAPlaceAreGivenOneWhenMoved() async throws {
        let list = SpaceList(file: file)
        let home = CustomSpace(name: "Home")
        let errands = CustomSpace(name: "errands")
        list.applyRemote(saved: [home, errands], deleted: [])
        let work = try list.add(named: "Work")
        XCTAssertEqual(list.spaces.map(\.name), ["errands", "Home", "Work"])

        var sent: [[UUID]] = []
        list.onChange = { saved, _ in sent.append(saved) }
        try list.move(fromOffsets: IndexSet(integer: 2), toOffset: 1)
        XCTAssertEqual(list.spaces.map(\.name), ["errands", "Work", "Home"])
        XCTAssertEqual(sent.map(Set.init), [[errands.id, work.id, home.id]])
        XCTAssertTrue(list.spaces.allSatisfy { $0.position != nil })
    }

    /// The joined Hubs' spaces in the person's order, on this device: a Hub not yet put in order, such as one just
    /// joined, follows in the order it was joined, and one left keeps its place for when it is joined again.
    func testHubSpacesKeepThePersonsOrder() async {
        var order = HubSpaceOrder()
        XCTAssertEqual(order.sorted(["studio", "office", "home"]) { $0 }, ["studio", "office", "home"])

        order.move(["studio", "office", "home"], fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(order.sorted(["studio", "office", "home"]) { $0 }, ["home", "studio", "office"])
        XCTAssertEqual(order.sorted(["studio", "lab", "office", "home"]) { $0 }, ["home", "studio", "office", "lab"])

        // With office left, studio moves above home; office comes back after them.
        order.move(["home", "studio"], fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(order.sorted(["studio", "office", "home"]) { $0 }, ["studio", "home", "office"])

        XCTAssertEqual(HubSpaceOrder(stored: order.stored), order)
        XCTAssertEqual(HubSpaceOrder(stored: ""), HubSpaceOrder())
    }
}
