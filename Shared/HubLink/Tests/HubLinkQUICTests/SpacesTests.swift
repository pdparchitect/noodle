// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

final class SpacesTests: XCTestCase {
    private let here = ("this-mac", "This Mac", "own")
    private let hubs = [("studio", "Studio"), ("home", "Home")]

    func testChoicesAndStoredSelection() {
        let work = CustomSpace(name: "Work")
        func spaces(_ stored: String?) -> Spaces {
            Spaces(stored: stored, here: here, hubs: hubs, order: HubSpaceOrder(keys: ["home"]), custom: [work])
        }
        let menu = spaces(nil)
        XCTAssertEqual(menu.choices.map(\.choice), [.all, .here, .hub("home"), .hub("studio"), .custom(work.id)])
        XCTAssertEqual(menu.choices.map(\.title), ["All", "This Mac", "Home", "Studio", "Work"])
        for (choice, _) in menu.choices {
            XCTAssertEqual(spaces(menu.stored(choice)).shown, choice)
        }
        XCTAssertNil(menu.stored(.all))
        XCTAssertEqual(menu.stored(.here), "this-mac")
        XCTAssertEqual(menu.stored(.custom(work.id)), work.id.uuidString)
        XCTAssertEqual(spaces("studio").shown, .hub("studio"))
        XCTAssertEqual(spaces(work.id.uuidString).shownCustom, work)
        XCTAssertEqual(Spaces(stored: work.id.uuidString, here: here, hubs: hubs, custom: []).shown, .all)
        XCTAssertEqual(Spaces(stored: "this-mac", here: here, hubs: hubs, custom: []).shown, .here)
    }

    func testWithoutAHubThisDeviceIsAll() {
        for key in ["this-mac", "studio"] {
            let spaces = Spaces(stored: key, here: here, hubs: [], custom: [])
            XCTAssertEqual(spaces.choices.map(\.choice), [.all])
            XCTAssertEqual(spaces.shown, .all)
        }
    }

    func testAllLocalAndHubConversations() {
        let local = UUID(), home = UUID(), studio = UUID()
        func ids(_ stored: String?) -> Set<UUID>? {
            let spaces = Spaces(stored: stored, here: here, hubs: hubs, custom: [])
            return spaces.conversationIDs(all: [local, home, studio], onHubs: [home, studio],
                                          onHub: { $0 == "home" ? [home] : [studio] },
                                          resolve: { _, _ in XCTFail("No custom members"); return nil })
        }
        XCTAssertNil(ids(nil))
        XCTAssertNil(ids("left"))
        XCTAssertEqual(ids("this-mac"), [local])
        XCTAssertEqual(ids("home"), [home])
    }

    func testStoredMembersAndPinsSurviveLeavingAndRejoining() {
        let old = CustomSpace.Member(hub: nil, id: UUID())
        let own = CustomSpace.Member(hub: "own", id: UUID())
        let remote = CustomSpace.Member(hub: "studio", id: UUID())
        let work = CustomSpace(name: "Work", members: [old, own, remote], pins: [remote, own, old])
        let away = Spaces(stored: work.id.uuidString, here: here, hubs: [], custom: [work])
        let joined = Spaces(stored: work.id.uuidString, here: here, hubs: hubs, custom: [work])
        let mirrored = UUID()
        func resolve(_ key: String?, _ id: UUID) -> UUID? {
            key == nil ? id : mirrored
        }
        XCTAssertEqual(away.customPins(resolve: resolve), [own.id, old.id])
        XCTAssertNil(away.heldMember(for: mirrored, in: work, resolve: resolve))
        XCTAssertEqual(joined.customPins(resolve: resolve), [mirrored, own.id, old.id])
        XCTAssertEqual(joined.heldPin(for: mirrored, in: work, resolve: resolve), remote)
        let all = CustomSpace(id: CustomSpace.allID, name: "", pins: [remote, old])
        XCTAssertEqual(joined.pins(in: all, resolve: resolve), [mirrored, old.id])
        XCTAssertEqual(away.pins(in: all, resolve: resolve), [old.id])
        XCTAssertEqual(joined.heldMember(for: old.id, in: work, resolve: resolve), old)
        XCTAssertEqual(joined.heldMember(for: own.id, in: work, resolve: resolve), own)
        XCTAssertEqual(joined.heldMember(for: mirrored, in: work, resolve: resolve), remote)
    }

    func testPhoneHasNoLocalChoiceAndKeepsHubIdentitiesDistinct() {
        let id = UUID()
        let members = ["home", "studio", nil].map { CustomSpace.Member(hub: $0, id: id) }
        let work = CustomSpace(name: "Work", members: members)
        let phone = Spaces(stored: work.id.uuidString, hubs: hubs, custom: [work])
        XCTAssertEqual(phone.choices.map(\.choice), [.all, .hub("studio"), .hub("home"), .custom(work.id)])
        let ids = phone.conversationIDs(all: [String](), onHubs: [], onHub: { _ in [] },
                                        resolve: { key, id in key.map { $0 + id.uuidString } })
        XCTAssertEqual(ids, ["home" + id.uuidString, "studio" + id.uuidString])
        XCTAssertEqual(phone.customPins(resolve: { _, id in id }), [])
        XCTAssertNil(Spaces(stored: "", hubs: hubs, custom: [work]).customPins(resolve: { _, id in id }))
    }
}
