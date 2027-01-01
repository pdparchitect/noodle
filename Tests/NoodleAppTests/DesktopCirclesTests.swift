// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleCore
import XCTest
@testable import Noodle

@MainActor final class DesktopCirclesTests: XCTestCase {
    private let laptop = CirclePlacement.Display(id: "laptop", visible: CGRect(x: 0, y: 30, width: 1200, height: 800))
    private let external = CirclePlacement.Display(id: "external", visible: CGRect(x: -1600, y: 0, width: 1600, height: 1000))

    func testRememberedDisplayWinsAgainWhenItReturns() throws {
        var place = CirclePlacement()
        place.put(CGPoint(x: 300, y: 230), on: laptop)
        place.put(CGPoint(x: -400, y: 500), on: external)
        let saved = try JSONDecoder().decode(CirclePlacement.self, from: JSONEncoder().encode(place))
        XCTAssertEqual(saved.center(on: [laptop]), CGPoint(x: 300, y: 230))
        XCTAssertEqual(saved.center(on: [laptop, external]), CGPoint(x: -400, y: 500))
        let resized = CirclePlacement.Display(id: "external", visible: CGRect(x: 0, y: 40, width: 800, height: 500))
        XCTAssertEqual(saved.center(on: [resized]), CGPoint(x: 600, y: 290))
    }

    func testAMissingDisplayKeepsTheWholeCircleOnTheNearestScreen() {
        var place = CirclePlacement()
        place.put(CGPoint(x: -400, y: 990), on: external)
        let distant = CirclePlacement.Display(id: "distant", visible: CGRect(x: 1200, y: 0, width: 1200, height: 900))
        XCTAssertEqual(place.center(on: [distant, laptop]), CGPoint(x: 32, y: 798))
        XCTAssertEqual(place.center(on: [external]), CGPoint(x: -400, y: 968))
        XCTAssertNil(place.center(on: []))
    }

    func testTwoDisplacedCirclesDoNotCoverEachOtherOrALocalCircle() throws {
        let a = UUID(), b = UUID(), c = UUID()
        var first = CirclePlacement(), second = CirclePlacement(), local = CirclePlacement()
        first.put(CGPoint(x: -500, y: 300), on: external)
        second.put(CGPoint(x: -200, y: 300), on: external)
        local.put(CGPoint(x: 32, y: 300), on: laptop)
        let places = [a: first, b: second, c: local]
        let centers = CirclePlacement.centers(for: places, on: [laptop])
        XCTAssertEqual(centers[c], CGPoint(x: 32, y: 300))
        for (left, right) in [(a, b), (b, c), (a, c)] {
            let p = try XCTUnwrap(centers[left]), q = try XCTUnwrap(centers[right])
            XCTAssertGreaterThanOrEqual(max(abs(p.x - q.x), abs(p.y - q.y)), CirclePlacement.side)
        }
        let reconnected = CirclePlacement.centers(for: places, on: [laptop, external])
        XCTAssertEqual(reconnected[a], CGPoint(x: -500, y: 300))
        XCTAssertEqual(reconnected[b], CGPoint(x: -200, y: 300))
    }

    func testPickerStacksDownTheRightEdgeOfEachDisplay() {
        let first = laptop.pickerPosition(avoiding: [])
        let second = laptop.pickerPosition(avoiding: [first])
        XCTAssertEqual(first, CGPoint(x: 1168, y: 798))
        XCTAssertEqual(second, CGPoint(x: 1168, y: 726))
        XCTAssertEqual(external.pickerPosition(avoiding: [first, second]), CGPoint(x: -32, y: 968))
        XCTAssertEqual(laptop.pickerPosition(avoiding: [second]), CGPoint(x: 1168, y: 654))
        XCTAssertEqual(laptop.pickerPosition(avoiding: [CGPoint(x: 1140, y: 788)]), CGPoint(x: 1168, y: 654))
    }

    func testFullPickerColumnReusesGapsThenStartsAnotherColumn() {
        let small = CirclePlacement.Display(id: "small", visible: CGRect(x: 0, y: 0, width: 200, height: 208))
        let top = CGPoint(x: 168, y: 176), middle = CGPoint(x: 168, y: 104), bottom = CGPoint(x: 168, y: 32)
        XCTAssertEqual(small.pickerPosition(avoiding: [top, bottom]), middle)
        XCTAssertEqual(small.pickerPosition(avoiding: [top, middle, bottom]), CGPoint(x: 96, y: 176))
    }

    func testFirstClickOnCloseBeforeHoverDismissesWithoutTyping() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let name = "desktop-circles-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let id = f.directA.id
        defaults.set(try JSONEncoder().encode([id: CirclePlacement()]), forKey: DesktopCircles.key)
        let owner = DesktopCircles(defaults: defaults)
        let circle = DesktopCircle(id: id, store: f.store, owner: owner)
        defer { circle.close() }
        XCTAssertTrue(owner.isShown(id))
        XCTAssertFalse(circle.hovering)
        circle.click(at: CGPoint(x: 12, y: 12))
        XCTAssertFalse(owner.isShown(id))
        XCTAssertFalse(circle.composing)
        XCTAssertFalse(circle.panel.canBecomeKey)
        XCTAssertFalse(CirclePlacement.closeTarget.contains(CGPoint(x: 32, y: 32)))
    }

    func testOnlyTheComposerCanTakeKey() {
        let panel = DesktopCirclePanel()
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.canBecomeKey)
        panel.typing = true
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        panel.close()
    }

    func testAGroupAndADeletedOrArchivedBotCannotComeBack() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let group = try f.group()
        XCTAssertFalse(DesktopCircles.eligible(group.id, store: f.store))
        XCTAssertTrue(DesktopCircles.eligible(f.directA.id, store: f.store))
        XCTAssertTrue(f.store.setArchived(true, agentID: f.a.id))
        try f.repository.deleteAgent(f.b)
        f.store.reload()
        XCTAssertFalse(DesktopCircles.eligible(f.directA.id, store: f.store))
        XCTAssertFalse(DesktopCircles.eligible(f.directB.id, store: f.store))

        let name = "desktop-circles-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let saved = [f.directA.id: CirclePlacement(), f.directB.id: CirclePlacement()]
        defaults.set(try JSONEncoder().encode(saved), forKey: DesktopCircles.key)
        let circles = DesktopCircles(defaults: defaults)
        XCTAssertTrue(circles.isShown(f.directA.id))
        XCTAssertTrue(circles.isShown(f.directB.id))
        circles.install(store: f.store)
        let restored = DesktopCircles(defaults: defaults)
        XCTAssertFalse(restored.isShown(f.directA.id))
        XCTAssertFalse(restored.isShown(f.directB.id))
    }

    func testSendingOnceLeavesTheOpenChatDraftAndTheOtherBotAlone() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let circle = DesktopCircle(id: f.directA.id, store: f.store, owner: DesktopCircles.shared)
        defer { circle.close() }
        let before = f.store.messages(for: f.directA).count
        let other = f.store.messages(for: f.directB)
        f.store.setDraft("Keep this", for: f.directA.id)
        circle.draft = "   "
        circle.send()
        circle.draft = "From the desktop"
        circle.send()
        circle.send()
        XCTAssertNil(circle.problem)
        XCTAssertTrue(circle.draft.isEmpty)
        XCTAssertEqual(f.store.draft(for: f.directA.id), "Keep this")
        XCTAssertEqual(f.store.messages(for: f.directA).dropFirst(before).map(\.body), ["From the desktop"])
        XCTAssertEqual(f.store.messages(for: f.directB).map(\.id), other.map(\.id))
        XCTAssertTrue(f.store.setArchived(true, agentID: f.a.id))
        circle.draft = "Too late"
        circle.send()
        XCTAssertEqual(f.store.messages(for: f.directA).count, before + 1)
    }

    func testAMirroredBotUsesItsLocalChatIDWhileOffline() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Studio", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let remote = UUID()
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": remote.uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        defer { store.stopMonitoring() }
        XCTAssertNotNil(store.hubMirror(forAgent: f.a.id))
        XCTAssertTrue(DesktopCircles.eligible(f.directA.id, store: store))
        XCTAssertFalse(DesktopCircles.eligible(remote, store: store))
        let circle = DesktopCircle(id: f.directA.id, store: store, owner: DesktopCircles.shared)
        defer { circle.close() }
        circle.draft = "For Studio"
        circle.send()
        XCTAssertNil(circle.problem)
        XCTAssertEqual(store.messages(for: f.directA).last?.body, "For Studio")
    }
}
