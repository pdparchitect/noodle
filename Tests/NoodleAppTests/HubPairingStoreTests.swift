// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import HubMac
import NoodleHubClient
@testable import Noodle
import NoodleCore
@testable import NoodleRuntimeSettings
import XCTest

@MainActor final class HubPairingStoreTests: XCTestCase {
    private let invitation = LinkInvitation(hubName: "Mac mini", hubKey: LinkIdentity().publicKey,
        endpoints: [LinkEndpoint(host: "Mac-mini.local", port: 38_415)], userName: "Ada",
        joinKey: LinkIdentity().privateKey.rawRepresentation, expires: Date().addingTimeInterval(600))

    func testInvitationLinksOpenCompanionsReadyToJoin() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        XCTAssertTrue(f.store.receiveHubInvitation(invitation.url(scheme: "noodle-dev")))
        XCTAssertEqual(f.store.selectedSettingsTab, .hub)
        XCTAssertEqual(f.store.pendingHubInvitation, invitation.url(scheme: "noodle-dev").absoluteString)
    }

    func testOtherLinksAreNotInvitations() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        XCTAssertFalse(f.store.receiveHubInvitation(URL(string: "noodle://oauth/callback?code=1")!))
        XCTAssertNil(f.store.pendingHubInvitation)
    }

    func testJoinedHubsAreKeptWithNoodlesData() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        XCTAssertTrue(f.store.hubs.hubs.isEmpty)
        XCTAssertNil(f.store.hubs.joinError)
    }
}

final class HubHarnessChoiceTests: XCTestCase {
    /// The bot editor keeps a Hub harness in the same string as a local one.
    func testAHubHarnessSurvivesTheEditorsSelection() throws {
        let hub = LinkIdentity().publicKey
        let profile = UUID()
        let choice = HubHarnessChoice(hub: hub, provider: "claude-code", profile: profile)
        XCTAssertEqual(HubHarnessChoice(identifier: choice.identifier), choice)
        let system = HubHarnessChoice(hub: hub, provider: "codex", profile: nil)
        XCTAssertEqual(HubHarnessChoice(identifier: system.identifier), system)
        XCTAssertNil(HubHarnessChoice(identifier: "claude-code"))
    }
}

/// All shows every bot and group with this Mac's own pins; a joined Hub's space shows only that Hub's, with the pins it keeps.
@MainActor final class SpaceStoreTests: XCTestCase {
    func testAHubsSpaceShowsItsBotsAndPins() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        // Pretend Fixture bot A is on a joined Hub, pinned there, while bot B stays on this Mac, pinned here.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0,
                                    "pinnedAt": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        try f.repository.savePinnedConversationIDs([f.directB.id])
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let mirror = try XCTUnwrap(store.hubMirror(forAgent: f.a.id))

        XCTAssertNil(store.spaceMirror)
        XCTAssertEqual(Set(store.filteredConversations.map(\.id)), [f.directA.id, f.directB.id])
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directB.id])
        XCTAssertEqual(store.directConversations.map(\.id), [f.directA.id])

        store.showSpace(mirror)
        XCTAssertEqual(store.filteredConversations.map(\.id), [f.directA.id])
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directA.id])
        XCTAssertTrue(store.isPinned(f.directA.id))
        XCTAssertTrue(store.directConversations.isEmpty)

        // Kept for the next launch.
        let again = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertTrue(again.spaceMirror === again.hubMirror(forAgent: f.a.id))
        again.showSpace(nil)
        XCTAssertEqual(again.pinnedConversations.map(\.id), [f.directB.id])
    }

    func testDeletingAnotherSpaceKeepsThisMacSelected() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        store.showThisMac()
        XCTAssertTrue(store.showsThisMac)
        store.deleteSpace(space.id)
        XCTAssertTrue(store.showsThisMac)
        XCTAssertEqual(UserDefaults.standard.string(forKey: NoodleStore.spaceKey), "this-mac")
        XCTAssertTrue(store.customSpaces.isEmpty)
    }

    /// The joined Hubs' spaces follow All in the order the person drags them into, kept for the next launch.
    func testHubSpacesKeepThePersonsOrder() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: HubSpaceOrder.key)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: HubSpaceOrder.key) }
        for name in ["Mac mini", "Studio"] {
            let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let hub: [String: Any] = ["name": name, "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                      "endpoints": [], "userName": "Ada"]
            try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        }
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let joined = store.spaceMirrors.compactMap(\.pairing.hub?.name)
        XCTAssertEqual(Set(joined), ["Mac mini", "Studio"])

        store.moveHubSpaces(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(store.spaceMirrors.compactMap(\.pairing.hub?.name), joined.reversed())
        let again = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertEqual(again.spaceMirrors.compactMap(\.pairing.hub?.name), joined.reversed())
    }
}

/// A space the person makes gathers bots and groups from any Hub and this Mac, with pins of its own.
@MainActor final class CustomSpaceStoreTests: XCTestCase {
    /// A group is made or filled in a space, so that space's bots are offered before the others.
    func testGroupCandidatesOfferTheShownSpacesBotsFirst() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let all = store.groupCandidates(on: nil).map(\.id)
        let last = try XCTUnwrap(all.last)
        XCTAssertEqual(Set(all), [f.a.id, f.b.id])

        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        store.setMember(true, of: space.id, conversationID: last == f.a.id ? f.directA.id : f.directB.id)
        XCTAssertEqual(store.groupCandidates(on: nil).map(\.id), all.reversed())

        store.showSpace(nil)
        XCTAssertEqual(store.groupCandidates(on: nil).map(\.id), all)
    }

    func testACustomSpaceGathersBotsFromAnywhereWithItsOwnPins() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        // Pretend Fixture bot A is on a joined Hub, while bot B stays on this Mac.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = LinkIdentity().publicKey.x963.base64EncodedString()
        let hub: [String: Any] = ["name": "Mac mini", "key": key, "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let remote = UUID()
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": remote.uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        // One member is on a Hub this Mac has left; it stays in the space for when it is joined again.
        let away = CustomSpace.Member(hub: LinkIdentity().publicKey.x963.base64EncodedString(), id: UUID())
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        // As before this Mac served any device.
        store.thisMac.key = nil

        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        XCTAssertEqual(store.shownCustomSpace?.id, space.id)
        XCTAssertTrue(store.filteredConversations.isEmpty)

        store.setMember(true, of: space.id, conversationID: f.directA.id)
        store.setMember(true, of: space.id, conversationID: f.directB.id)
        XCTAssertEqual(Set(store.filteredConversations.map(\.id)), [f.directA.id, f.directB.id])
        XCTAssertTrue(store.isMember(f.directA.id, of: space.id))
        // Named as every device knows them: a Hub bot by its Hub and conversation there, this Mac's own by its ID here.
        XCTAssertEqual(SpaceList(file: f.repository.rootURL.appendingPathComponent("spaces.json")).spaces.first?.members,
                       [CustomSpace.Member(hub: key, id: remote), CustomSpace.Member(hub: nil, id: f.directB.id)])

        store.setPinned(true, conversationID: f.directB.id)
        store.setPinned(true, conversationID: f.directA.id)
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directB.id, f.directA.id])
        XCTAssertTrue(store.directConversations.isEmpty)
        // All's pins are untouched.
        XCTAssertEqual(store.allPinnedConversationIDs, [])

        try SpaceList(file: f.repository.rootURL.appendingPathComponent("spaces.json")).setMember(true, away, of: space.id)
        store.reload()
        store.renameSpace(space.id, to: "Projects")

        // Leaving the space drops its pin there too.
        store.setMember(false, of: space.id, conversationID: f.directB.id)
        XCTAssertEqual(store.filteredConversations.map(\.id), [f.directA.id])
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directA.id])

        // Kept for the next launch, with the unreachable member still there.
        let again = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertEqual(again.shownCustomSpace?.name, "Projects")
        XCTAssertEqual(again.shownCustomSpace?.members, [CustomSpace.Member(hub: key, id: remote), away])
        XCTAssertEqual(again.pinnedConversations.map(\.id), [f.directA.id])
        XCTAssertNil(again.spaceMirror)

        again.deleteSpace(space.id)
        XCTAssertNil(again.shownCustomSpace)
        XCTAssertTrue(again.customSpaces.isEmpty)
        XCTAssertEqual(Set(again.filteredConversations.map(\.id)), [f.directA.id, f.directB.id])
    }

    /// Edit Spaces' Delete only asks; the space goes once the person confirms, and its bots and groups stay.
    func testDeletingASpaceAsksFirst() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        store.setMember(true, of: space.id, conversationID: f.directA.id)

        store.askToDeleteSpace(space.id)
        XCTAssertEqual(store.spaceBeingDeleted?.name, "Work")
        XCTAssertEqual(store.customSpaces.map(\.id), [space.id])

        // Cancel keeps it.
        store.spaceBeingDeleted = nil
        XCTAssertEqual(store.customSpaces.map(\.id), [space.id])
        XCTAssertEqual(store.shownCustomSpace?.id, space.id)

        store.askToDeleteSpace(space.id)
        store.confirmSpaceDeletion()
        XCTAssertNil(store.spaceBeingDeleted)
        XCTAssertTrue(store.customSpaces.isEmpty)
        XCTAssertEqual(Set(store.filteredConversations.map(\.id)), [f.directA.id, f.directB.id])
    }

    func testColumnsOnlyShowWhatTheSpaceHolds() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let columns = ColumnsModel()
        let work = try XCTUnwrap(store.addSpace(named: "Work"))
        store.setMember(true, of: work.id, conversationID: f.directB.id)
        let home = try XCTUnwrap(store.addSpace(named: "Home"))
        store.setMember(true, of: home.id, conversationID: f.directA.id)
        addTeardownBlock { @MainActor in
            for space in [work.id.uuidString, home.id.uuidString] {
                for id in columns.open(in: space) { _ = columns.close(id, in: space) }
            }
        }

        // A column opened in Home is not carried into Work, which does not hold it.
        columns.show(f.directA.id, in: store.space)
        store.showSpace(custom: work.id)
        XCTAssertNil(columns.enter(store.space, selected: f.directA.id, holds: store.spaceHolds))
        XCTAssertEqual(columns.open(in: store.space), [])

        // One the space holds starts it.
        store.setMember(true, of: work.id, conversationID: f.directA.id)
        XCTAssertEqual(columns.enter(store.space, selected: f.directA.id, holds: store.spaceHolds), f.directA.id)
        XCTAssertEqual(columns.open(in: store.space), [f.directA.id])

        // A column whose conversation has left the space closes.
        columns.show(f.directB.id, in: store.space)
        store.showSpace(custom: home.id)
        store.setMember(false, of: work.id, conversationID: f.directA.id)
        store.showSpace(custom: work.id)
        XCTAssertEqual(columns.enter(store.space, selected: f.directA.id, holds: store.spaceHolds), f.directB.id)
        XCTAssertEqual(columns.open(in: store.space), [f.directB.id])
    }

    /// Once this Mac has served its owner's devices, they name its bots by its key, so spaces here do too.
    func testThisMacsBotsAreNamedAsItsDevicesNameThem() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        store.thisMac.key = "this-mac"
        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        // Added on the phone, and before this Mac served any device.
        try store.spaceList.setMember(true, CustomSpace.Member(hub: "this-mac", id: f.directA.id), of: space.id)
        try store.spaceList.setMember(true, CustomSpace.Member(hub: nil, id: f.directB.id), of: space.id)
        XCTAssertEqual(Set(store.filteredConversations.map(\.id)), [f.directA.id, f.directB.id])
        XCTAssertTrue(store.isMember(f.directB.id, of: space.id))

        store.setPinned(true, conversationID: f.directB.id)
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directB.id])
        store.setMember(false, of: space.id, conversationID: f.directB.id)
        store.setMember(false, of: space.id, conversationID: f.directA.id)
        XCTAssertEqual(store.shownCustomSpace?.members, [])
        XCTAssertEqual(store.shownCustomSpace?.pins, [])

        store.setMember(true, of: space.id, conversationID: f.directB.id)
        XCTAssertEqual(store.shownCustomSpace?.members, [CustomSpace.Member(hub: "this-mac", id: f.directB.id)])
    }

    /// A space deleted on another device while shown here leaves All shown, and the Spaces menu says so.
    func testASpaceDeletedElsewhereLeavesAll() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        XCTAssertFalse(store.isShowingAll)
        store.spaceList.applyRemote(saved: [], deleted: [space.id])
        XCTAssertTrue(store.isShowingAll)
        XCTAssertEqual(Set(store.filteredConversations.map(\.id)), [f.directA.id, f.directB.id])
    }

    /// A bot or group made while a space is shown joins it, so it appears there.
    func testNewGroupsJoinTheShownSpace() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let space = try XCTUnwrap(store.addSpace(named: "Work"))

        XCTAssertTrue(store.createGroup(named: "Team", publicDescription: "", participantIDs: [f.a.id]))
        let group = try XCTUnwrap(store.selectedConversationID)
        XCTAssertTrue(store.isMember(group, of: space.id))
        XCTAssertEqual(store.filteredConversations.map(\.id), [group])
    }
}

/// This Mac's space shows only the bots and groups kept here, with pins of its own.
@MainActor final class ThisMacSpaceTests: XCTestCase {
    func testThisMacsSpaceLeavesOutTheHubs() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        // Pretend Fixture bot A is on a joined Hub, while bot B stays on this Mac.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        try f.repository.savePinnedConversationIDs([f.directB.id, f.directA.id])
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)

        store.showThisMac()
        XCTAssertTrue(store.showsThisMac)
        XCTAssertFalse(store.isShowingAll)
        XCTAssertEqual(store.filteredConversations.map(\.id), [f.directB.id])
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directB.id])
        store.setPinned(false, conversationID: f.directB.id)
        XCTAssertEqual(try f.repository.loadPinnedConversationIDs(), [f.directA.id])

        // All shows this Mac's until its own are changed; then each keeps its own, All's named for every device.
        store.show(.all)
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directA.id])
        store.thisMac.key = "this-mac"
        store.setPinned(true, conversationID: f.directB.id)
        XCTAssertEqual(store.pinnedConversations.map(\.id), [f.directA.id, f.directB.id])
        XCTAssertEqual(store.spaceList.space(CustomSpace.allID)?.pins.last, CustomSpace.Member(hub: "this-mac", id: f.directB.id))
        XCTAssertNotNil(store.spaceList.space(CustomSpace.allID)?.pins.first?.hub, "On the other Hub, by its key")
        store.showThisMac()
        XCTAssertEqual(store.pinnedConversations.map(\.id), [])
        XCTAssertEqual(try f.repository.loadPinnedConversationIDs(), [f.directA.id])
        XCTAssertNil(store.spaceHarnessIdentifier)

        // Kept for the next launch; with no Hub joined it is the same as All, which shows instead.
        XCTAssertTrue(NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false).showsThisMac)
        try FileManager.default.removeItem(at: folder)
        let alone = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertFalse(alone.showsThisMac)
        XCTAssertTrue(alone.isShowingAll)
    }

    /// A group kept on this Mac with a Hub's bot in it is this Mac's: the Hub only holds a copy for its bot to take part
    /// from, so it shows in This Mac, not in the Hub's space.
    func testAGroupKeptHereWithAHubsBotStaysInThisMacsSpace() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let onHub = try f.group([f.a.id], name: "On the Hub")
        let keptHere = try f.group([f.a.id, f.b.id], name: "Kept here")
        // Pretend bot A and the first group are on a joined Hub, which holds a copy of the second, kept here.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        let groups: [[String: Any]] = [
            ["remote": UUID().uuidString, "conversation": onHub.id.uuidString, "synced": 0],
            ["remote": UUID().uuidString, "conversation": keptHere.id.uuidString, "synced": 0, "keptHere": true],
        ]
        try JSONSerialization.data(withJSONObject: groups).write(to: folder.appendingPathComponent("groups.json"))
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let mirror = try XCTUnwrap(store.hubMirror(forAgent: f.a.id))

        store.showSpace(mirror)
        XCTAssertEqual(Set(store.filteredConversations.map(\.id)), [f.directA.id, onHub.id])
        store.showThisMac()
        XCTAssertEqual(Set(store.filteredConversations.map(\.id)), [f.directB.id, keptHere.id])
    }
}

/// New bots and groups start on the Hub whose space is shown, so they appear there; the person can still choose another place.
@MainActor final class SpaceCreationTests: XCTestCase {
    func testNewBotsAndGroupsStartOnTheShownHub() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        // Pretend Fixture bot A is on a joined Hub that lends Codex; bot B stays on this Mac.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = LinkIdentity().publicKey
        let hub: [String: Any] = ["name": "Mac mini", "key": key.x963.base64EncodedString(), "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let status = LinkStatus(hubName: "Mac mini", userName: "Ada", planName: "Family",
                                harnesses: [LinkHarness(provider: "codex", providerName: "Codex", profileName: nil)], endpoints: [])
        try JSONEncoder().encode(status).write(to: folder.appendingPathComponent("status.json"))
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let mirror = try XCTUnwrap(store.hubMirror(forAgent: f.a.id))

        XCTAssertNil(store.spaceHarnessIdentifier)
        XCTAssertNil(store.groupCreationHub(participantIDs: []))

        store.showSpace(mirror)
        XCTAssertEqual(store.spaceHarnessIdentifier, HubHarnessChoice(hub: key, provider: "codex", profile: nil).identifier)
        XCTAssertTrue(store.groupCreationHub(participantIDs: []) === mirror)
        XCTAssertTrue(store.groupCreationHub(participantIDs: [f.a.id]) === mirror)
        // A group started from this Mac's bot stays on this Mac.
        XCTAssertNil(store.groupCreationHub(participantIDs: [f.b.id]))
    }
}

/// A bot kept on a Hub uses only the Hub's tools, never this Mac's.
@MainActor final class HubBotAssignmentTests: XCTestCase {
    /// A new bot can start on this Mac or any joined Hub; after that it keeps to the harnesses of where it is.
    func testABotOnlyTakesHarnessesFromWhereItIs() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        f.runtime.runtime.refreshCapabilities()
        // Fixture bot A is on a joined Hub that lends Codex, bot B stays on this Mac, and a second Hub lends Claude Code.
        func join(_ name: String, lending provider: String, mirroring entries: [[String: Any]]) throws -> LinkPublicKey {
            let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let key = LinkIdentity().publicKey
            let hub: [String: Any] = ["name": name, "key": key.x963.base64EncodedString(), "endpoints": [], "userName": "Ada"]
            try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
            let status = LinkStatus(hubName: name, userName: "Ada", planName: "Family",
                                    harnesses: [LinkHarness(provider: provider, providerName: provider, profileName: nil)], endpoints: [])
            try JSONEncoder().encode(status).write(to: folder.appendingPathComponent("status.json"))
            try JSONSerialization.data(withJSONObject: entries).write(to: folder.appendingPathComponent("mirror.json"))
            return key
        }
        let home = try join("Mac mini", lending: "codex", mirroring: [[
            "remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
            "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]])
        let other = try join("Studio", lending: "claude-code", mirroring: [])
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let local = store.runtime.availableInstallations
        XCTAssertFalse(local.isEmpty)

        let new = store.harnessChoices(for: nil)
        XCTAssertEqual(new.installations, local)
        XCTAssertEqual(new.hubs.map(\.name), ["Mac mini", "Studio"])

        let here = store.harnessChoices(for: f.b)
        XCTAssertEqual(here.installations, local)
        XCTAssertEqual(here.hubs.map(\.name), [])

        let onHub = store.harnessChoices(for: f.a)
        XCTAssertEqual(onHub.installations, [])
        XCTAssertEqual(onHub.hubs.map(\.name), ["Mac mini"])

        func save(_ agent: AgentRecord, on harness: String) -> Bool {
            store.updateAgent(agent, name: agent.displayName, harnessIdentifier: harness, modelIdentifier: nil, reasoningEffort: nil,
                avatarSymbolName: nil, avatarColorIndex: 0, avatarImageData: nil, publicDescription: "", backstory: "")
        }
        // The bot on this Mac cannot move to a Hub, and the bot on a Hub cannot move here or to another Hub.
        XCTAssertFalse(save(f.b, on: HubHarnessChoice(hub: home, provider: "codex", profile: nil).identifier))
        XCTAssertEqual(try f.repository.loadAgents().first { $0.id == f.b.id }?.harnessIdentifier, f.b.harnessIdentifier)
        XCTAssertFalse(save(f.a, on: HarnessProvider.codex.rawValue))
        XCTAssertFalse(save(f.a, on: HubHarnessChoice(hub: other, provider: "claude-code", profile: nil).identifier))
    }

    /// A bot someone shared on a Hub is only talked with: Settings > Bots leaves it out and groups never offer it.
    func testABotSharedOnAHubIsOnlyTalkedWith() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        // Pretend Fixture bot A is this Mac's user's on a joined Hub, and bot B someone shared there.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let own: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                  "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        let shared: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                     "agent": f.b.id.uuidString, "conversation": f.directB.id.uuidString, "synced": 0,
                                     "owner": "Bea"]
        try JSONSerialization.data(withJSONObject: [own, shared]).write(to: folder.appendingPathComponent("mirror.json"))
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let mirror = try XCTUnwrap(store.hubMirror(forAgent: f.b.id))

        XCTAssertFalse(store.isShared(f.a.id))
        XCTAssertTrue(store.isShared(f.b.id))
        XCTAssertEqual(store.groupCandidates(on: mirror).map(\.id), [f.a.id])
        XCTAssertEqual(store.configurableAgents.map(\.id), [f.a.id])
    }

    /// A bot of this Mac's user's kept on a Hub runs there, so there is no activity or workspace here to show.
    func testABotOnAHubDoesNotRunHere() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        // Pretend Fixture bot A was made on a joined Hub, while bot B stays on this Mac.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertNotNil(store.hubMirror(forAgent: f.a.id))

        XCTAssertFalse(store.runsHere(f.a.id))
        XCTAssertTrue(store.runsHere(f.b.id))
    }

    /// A bot here shared through a Hub talks with people there in conversations this Mac keeps for it,
    /// which are theirs: none shows here, however the conversations are read again, and the bot still runs here.
    func testConversationsOfPeopleABotIsSharedWithAreNotShownHere() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let guest = try f.repository.createGuestConversation(with: f.a, guest: ConversationGuest(id: UUID(), name: "Grace"))
        _ = try f.repository.sendUserMessage(conversationID: guest.id, body: "Hello")
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertFalse(store.conversations.contains { $0.id == guest.id })
        XCTAssertNil(store.messagesByConversation[guest.id])
        store.refreshTranscripts()
        XCTAssertFalse(store.conversations.contains { $0.id == guest.id })
        XCTAssertTrue(store.conversations.contains { $0.id == f.directA.id })
        XCTAssertTrue(store.runsHere(f.a.id))
    }

    /// A bot here can be shared through every joined Hub whose people may share bots; a bot kept on a Hub cannot.
    func testABotHereIsSharedThroughEveryHubThatLetsItsPeopleShare() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        func join(_ name: String, canShareBots: Bool) throws {
            let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let hub: [String: Any] = ["name": name, "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                      "endpoints": [], "userName": "Ada"]
            try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
            try JSONEncoder().encode(LinkStatus(hubName: name, userName: "Ada", planName: "", harnesses: [], endpoints: [],
                                                canShareBots: canShareBots))
                .write(to: folder.appendingPathComponent("status.json"))
        }
        try join("Mac mini", canShareBots: true)
        try join("Studio", canShareBots: true)
        try join("Laptop", canShareBots: false)
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertEqual(Set(store.sharingHubs(forLocalAgent: f.a.id).compactMap(\.pairing.hub?.name)), ["Mac mini", "Studio"])
    }

    func testLocalToolAssignmentsFollowWhereBotsRun() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let controller = f.store.connectionsController
        controller.start(agents: f.store.agents)
        let account = try ToolConnection(name: "Fixture account", endpoint: URL(string: "https://example.com/mcp")!)
        try controller.save(account)
        try controller.setAssigned(true, account, to: f.a)

        // The picker may still be open when the bot starts running on another device.
        f.runtime.runtime.remoteAgentIDs = [f.a.id]
        XCTAssertEqual(controller.agents.map(\.id), [f.b.id])
        XCTAssertTrue(controller.holders(of: account).isEmpty)
        XCTAssertTrue(controller.selectedIDs(for: f.a).isEmpty)
        XCTAssertThrowsError(try controller.setAssigned(false, account, to: f.a))
        try controller.setAssigned(true, account, to: f.b)
        XCTAssertEqual(controller.holders(of: account).map(\.id), [f.b.id])

        // A move must not erase the saved local assignment.
        f.runtime.runtime.remoteAgentIDs = []
        XCTAssertEqual(Set(controller.holders(of: account).map(\.id)), [f.a.id, f.b.id])
    }

    func testBotRunningOnAnotherDeviceCannotSaveLocalResources() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        f.runtime.runtime.remoteAgentIDs = [f.a.id]
        XCTAssertNil(f.store.hubMirror(forAgent: f.a.id))
        XCTAssertFalse(f.store.updateAgent(f.a, name: f.a.displayName, harnessIdentifier: HarnessProvider.codex.rawValue,
            modelIdentifier: nil, reasoningEffort: nil, avatarSymbolName: nil, avatarColorIndex: 0,
            avatarImageData: nil, publicDescription: "", backstory: "", computerIDs: [], browserIDs: [], imageGeneration: true))
        XCTAssertFalse(f.store.imageGeneration.isAssigned(f.a.id))
    }

    func testThisMacsToolsAreNotGivenToAHubBot() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        // Pretend Fixture bot A was made on a joined Hub.
        let folder = f.repository.rootURL.appendingPathComponent("Hubs/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hub: [String: Any] = ["name": "Mac mini", "key": LinkIdentity().publicKey.x963.base64EncodedString(),
                                  "endpoints": [], "userName": "Ada"]
        try JSONSerialization.data(withJSONObject: hub).write(to: folder.appendingPathComponent("hub.json"))
        let entry: [String: Any] = ["remote": UUID().uuidString, "remoteConversation": UUID().uuidString,
                                    "agent": f.a.id.uuidString, "conversation": f.directA.id.uuidString, "synced": 0]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: folder.appendingPathComponent("mirror.json"))
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        let harness = try XCTUnwrap(store.hubMirror(forAgent: f.a.id)?.harness(ofAgent: f.a.id))

        let account = try ToolConnection(name: "Fixture account", endpoint: URL(string: "https://example.com/mcp")!)
        try store.connectionsController.save(account)
        store.connectionsController.start(agents: store.agents)
        XCTAssertEqual(store.connectionsController.agents.map(\.id), [f.b.id])
        XCTAssertThrowsError(try store.connectionsController.assign([account.id], to: f.a))
        XCTAssertTrue(store.connectionsController.registry.assigned(to: f.a.id).isEmpty)
        XCTAssertTrue(store.updateAgent(f.a, name: f.a.displayName, harnessIdentifier: harness.identifier,
                                        modelIdentifier: nil, reasoningEffort: nil, avatarSymbolName: nil, avatarColorIndex: 0,
                                        avatarImageData: nil, publicDescription: "", backstory: "",
                                        mcpConnectionIDs: [account.id]))
        XCTAssertEqual(store.connectionsController.selectedIDs(for: f.a), [])
    }
}

/// The owner's phone, joined to this Mac as a Hub, approves a tool's calls by a bot here for a while, which this Mac's own
/// Approvals then show, and stops it: over real QUIC on this Mac.
@MainActor final class ThisMacHubApprovalTests: XCTestCase {
    func testThePhoneApprovesForAWhileThroughThisMacsApprovals() async throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-this-mac-approvals-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let desk = f.store.approvals, repository = f.repository
        // No system notification, tool or bot runs here.
        desk.onPending = { _, _ in }
        desk.onDecided = { _, _ in }
        desk.withdrawNotification = { _ in }
        desk.decide = { approval, agent, approve in
            try repository.claimApproval(agentID: agent.id, id: approval.id, approve: approve, by: "Ada")
        }
        f.store.thisMac.placement = .init(directory: root.appendingPathComponent("This Mac"), port: 0, router: nil,
                                          localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await f.store.thisMac.setOn(true)
        addTeardownBlock { await f.store.thisMac.setOn(false) }
        let personal = try XCTUnwrap(f.store.thisMac.hub)
        guard case .listening = personal.link.state else { throw XCTSkip("Could not listen: \(personal.link.state)") }
        let phone = HubPairing(directory: root.appendingPathComponent("Phone"), deviceName: "iPhone")
        await phone.join(try personal.link.invite(personal.owner).url().absoluteString)
        XCTAssertNil(phone.error)
        func bot() async throws -> LinkBot? {
            guard case .bots(let bots) = try await phone.request(.bots) else { return nil }
            return bots.first { $0.id == f.a.id }
        }

        let held = try repository.addApproval(AgentApprovalRequest(
            agentID: f.a.id, conversationID: nil, provider: "linear", providerTitle: "Linear", tool: "save_issue", input: "{}", reason: "Files it"))
        desk.reload(agent: f.a.id)
        let before = try await bot()
        XCTAssertEqual(before?.approvals.map(\.id), [held.id])
        XCTAssertEqual(before?.approvalGrants, [])

        let answer = try await phone.request(.allowApprovals(LinkApprovalAllowance(botID: f.a.id, approvalID: held.id, seconds: 3600)))
        XCTAssertEqual(answer, .done)
        let running = try await bot()
        XCTAssertEqual(running?.approvals, [])
        XCTAssertEqual(running?.approvalGrants?.map(\.tool), ["save_issue"])
        let grant = try XCTUnwrap(desk.grant(of: f.a.id, provider: "linear", tool: "save_issue"), "This Mac's own menu shows it")

        _ = try await phone.request(.stopApprovals(LinkApprovalStop(botID: f.a.id, grantID: grant.id)))
        XCTAssertNil(desk.grant(of: f.a.id, provider: "linear", tool: "save_issue"))
        let stopped = try await bot()
        XCTAssertEqual(stopped?.approvalGrants, [])
    }
}

/// The owner's phone, joined to this Mac as a Hub, shares a bot that runs here with people on a Noodle Hub this Mac
/// joined: through Noodle, over real QUIC on this Mac.
@MainActor final class ThisMacHubSharingTests: XCTestCase {
    func testThePhoneSharesABotHereThroughAHubThisMacJoined() async throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-this-mac-sharing-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        // A Noodle Hub, Studio, with Ada and Grace, which this Mac joins as Ada.
        let studio = Hub(root: root.appendingPathComponent("Studio"), messenger: nil)
        try studio.repository.prepare()
        let link = HubLinkService(hubName: "Studio", directory: root.appendingPathComponent("Studio/Link"),
                                  access: studio.access, profiles: studio.harnessProfiles, bots: studio.bots, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let ada = try studio.access.addUser(named: "Ada"), grace = try studio.access.addUser(named: "Grace")
        await f.store.joinHub(try link.invite(ada).url().absoluteString)
        let joined = try XCTUnwrap(f.store.hubMirrors.first)
        XCTAssertEqual(joined.pairing.status?.canShareBots, true)

        // This Mac as a Hub, and the owner's phone joined to it.
        f.store.thisMac.placement = .init(directory: root.appendingPathComponent("This Mac"), port: 0, router: nil,
                                          localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await f.store.thisMac.setOn(true)
        addTeardownBlock { await f.store.thisMac.setOn(false) }
        let personal = try XCTUnwrap(f.store.thisMac.hub)
        guard case .listening = personal.link.state else { throw XCTSkip("Could not listen: \(personal.link.state)") }
        let phone = HubPairing(directory: root.appendingPathComponent("Phone"), deviceName: "iPhone")
        await phone.join(try personal.link.invite(personal.owner).url().absoluteString)
        XCTAssertNil(phone.error)

        guard case .hubSharing(let listed) = try await phone.request(.hubSharing(botID: f.a.id)) else { return XCTFail("no answer") }
        XCTAssertEqual(listed.map(\.name), ["Studio"])
        XCTAssertEqual(listed.first?.id, joined.sharingID)
        XCTAssertEqual(listed.first?.people.map(\.name), ["Grace"])
        XCTAssertEqual(listed.first?.sharedWith, [])

        guard case .hubSharing(let shared) = try await phone.request(.shareOnHub(botID: f.a.id, hub: joined.sharingID,
                                                                               people: [grace.id])) else {
            return XCTFail("no answer")
        }
        XCTAssertEqual(shared.first?.sharedWith, [grace.id])
        XCTAssertEqual(joined.hosting.sharedWith(agent: f.a.id), [grace.id], "Edit Bot on the Mac shows the same")
        XCTAssertEqual(studio.access.host(ofBot: f.a.id), studio.access.devices.first { $0.user == ada.id }?.id,
                       "The bot is on Studio, run by this Mac")
        XCTAssertTrue(try studio.repository.loadConversations().contains { $0.guest?.id == grace.id && $0.participantIDs == [f.a.id] })
    }
}

@MainActor final class HubChatCreationTests: HiddenViewTests {
    func testFailedAssignmentKeepsTheNewChatOpenAndItsErrorStaysWithThatChat() async throws {
        let f = try fixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-creation-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let studio = Hub(root: root.appendingPathComponent("Studio"), messenger: nil)
        try studio.repository.prepare()
        let link = HubLinkService(hubName: "Studio", directory: root.appendingPathComponent("Studio/Link"),
                                  access: studio.access, profiles: studio.harnessProfiles, bots: studio.bots, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let plan = try studio.access.addPlan(named: "Family")
        studio.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan)
        let ada = try studio.access.addUser(named: "Ada")
        studio.access.move(ada, to: plan)
        await f.store.joinHub(try link.invite(ada).url().absoluteString)
        let mirror = try XCTUnwrap(f.store.hubMirrors.first)
        let choice = HubHarnessChoice(hub: try XCTUnwrap(mirror.pairing.hub?.key), provider: "claude-code", profile: nil)
        // This Hub creates bots but has no connections service.
        XCTAssertTrue(f.store.createAgent(named: "Jeeves", harnessIdentifier: choice.identifier,
            modelIdentifier: nil, reasoningEffort: nil, avatarSymbolName: "sparkles", avatarColorIndex: 2,
            avatarImageData: nil, publicDescription: "Assistant", backstory: "Remember the project.",
            mcpConnectionIDs: [UUID()], introduces: false))
        try await wait { !f.store.assignmentProblems.isEmpty || f.store.errorMessage != nil }
        XCTAssertNil(f.store.errorMessage)
        let botChat = try XCTUnwrap(f.store.selectedConversation)
        XCTAssertEqual(botChat.kind, .direct)
        XCTAssertEqual(f.store.createdConversationToFocus, botChat.id)
        XCTAssertTrue(try XCTUnwrap(f.store.assignmentProblems[botChat.id]).contains("tool connections"))

        let other = try await mirror.createBot(LinkBotDraft(name: "Grace", provider: "claude-code"))
        let ids: Set<UUID> = [try XCTUnwrap(botChat.participantIDs.first), other.id]
        XCTAssertTrue(f.store.createGroup(named: "Project", publicDescription: "Research", participantIDs: ids, on: mirror))
        try await wait { f.store.selectedConversation?.kind == .group || f.store.errorMessage != nil }
        XCTAssertNil(f.store.errorMessage)
        let group = try XCTUnwrap(f.store.selectedConversation)
        XCTAssertEqual(Set(group.participantIDs), ids)
        XCTAssertEqual(f.store.createdConversationToFocus, group.id)
        XCTAssertNil(f.store.assignmentProblems[group.id])
        XCTAssertNotNil(f.store.assignmentProblems[botChat.id])
        f.store.selectedConversationID = f.directA.id
        XCTAssertNil(f.store.createdConversationToFocus)
    }
}

/// Where a chat effect comes from when a conversation is in front: this Mac for its own bots, the Hub for its.
@MainActor final class ChatEffectSourceTests: XCTestCase {
    func testEffectsComeFromThisMacOrTheHubTheConversationIsOn() async throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-effect-source-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let studio = Hub(root: root.appendingPathComponent("Studio"), messenger: nil)
        try studio.repository.prepare()
        let link = HubLinkService(hubName: "Studio", directory: root.appendingPathComponent("Studio/Link"),
                                  access: studio.access, profiles: studio.harnessProfiles, bots: studio.bots, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let plan = try studio.access.addPlan(named: "Family")
        studio.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan)
        let ada = try studio.access.addUser(named: "Ada")
        studio.access.move(ada, to: plan)
        await f.store.joinHub(try link.invite(ada).url().absoluteString)
        let mirror = try XCTUnwrap(f.store.hubMirrors.first)
        let standIn = try await mirror.createBot(LinkBotDraft(name: "Jeeves", provider: "claude-code"))
        let local = try XCTUnwrap(try f.repository.loadConversations().first { $0.participantIDs == [standIn.id] })
        let hubBot = try XCTUnwrap(try studio.repository.loadAgents().first)
        let remote = try XCTUnwrap(try studio.repository.loadConversations().first { $0.participantIDs == [hubBot.id] })

        // This Mac's own bot: from this Mac, once.
        let own = try f.repository.sendEffect(agentID: f.a.id, conversationID: f.directA.id, kind: "confetti")
        let first = await f.store.takeEffect(in: f.directA.id)
        XCTAssertEqual(first?.id, own.id)
        XCTAssertEqual(first?.kind, "confetti")
        let again = await f.store.takeEffect(in: f.directA.id)
        XCTAssertNil(again)

        // A Hub bot: from the Hub, where it waits for whichever device shows the conversation first.
        let onHub = try studio.repository.sendEffect(agentID: hubBot.id, conversationID: remote.id, kind: "fireworks")
        await mirror.sync()
        let fromHub = await f.store.takeEffect(in: local.id)
        XCTAssertEqual(fromHub?.id, onHub.id)
        XCTAssertNil(try studio.repository.takePendingEffect(conversationID: remote.id), "Taken on the Hub, for every device")
    }
}

/// A group's own Notifications level stays when Noodle quits and opens again, wherever the group is kept: on this Mac,
/// on this Mac with a joined Hub's bot in it, on the Hub, and on the Hub with a bot of this Mac's in it. Settings lists
/// each with where it is kept, and Reset All puts every one back on the default, here and on the Hub (#524).
@MainActor final class GroupNotificationsStoreTests: XCTestCase {
    func testAGroupsOwnLevelSurvivesARelaunchAndResetsFromSettings() async throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-group-levels-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let studio = Hub(root: root.appendingPathComponent("Studio"), messenger: nil)
        try studio.repository.prepare()
        let link = HubLinkService(hubName: "Studio", directory: root.appendingPathComponent("Studio/Link"),
                                  access: studio.access, profiles: studio.harnessProfiles, bots: studio.bots,
                                  connections: studio.connections, computers: studio.computers, browsers: studio.browsers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let plan = try studio.access.addPlan(named: "Family")
        studio.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan)
        let ada = try studio.access.addUser(named: "Ada")
        studio.access.move(ada, to: plan)
        await f.store.joinHub(try link.invite(ada).url().absoluteString)
        let mirror = try XCTUnwrap(f.store.hubMirrors.first)
        await mirror.sync()
        let jeeves = try await mirror.createBot(LinkBotDraft(name: "Jeeves", provider: "claude-code"))
        let alfred = try await mirror.createBot(LinkBotDraft(name: "Alfred", provider: "claude-code"))
        let onHub = try await mirror.createGroup(named: "Noodle Dev", publicDescription: "", agentIDs: [jeeves.id, alfred.id])
        let withThisMacsBot = try await mirror.createGroup(named: "CBK Dev", publicDescription: "", agentIDs: [jeeves.id, f.a.id])
        XCTAssertNil(mirror.error)
        f.store.reload()
        let here = try f.group([f.a.id, f.b.id], name: "Security Incident")
        let keptHere = try f.group([f.b.id, alfred.id], name: "Release")
        for _ in 0..<50 where !mirror.relays(conversation: keptHere.id) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(mirror.relays(conversation: keptHere.id))
        XCTAssertFalse(mirror.owns(conversation: keptHere.id))

        let levels: [UUID: LinkNotifications] = [onHub.id: .mentions, withThisMacsBot.id: .muted, here.id: .all, keptHere.id: .mentions]
        for (id, level) in levels { f.store.setNotifications(level, conversationID: id) }
        func onStudio() throws -> [LinkNotifications] { try studio.bots.groups(for: ada).compactMap(\.notifications) }
        for _ in 0..<50 where try onStudio().count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(Set(try onStudio()), [.mentions, .muted])
        for (id, level) in levels { XCTAssertEqual(f.store.chosenNotifications(of: id), level) }

        // Noodle quits and opens again: each level shows at once, and stays once the Hub has been asked.
        f.store.stopMonitoring()
        let relaunched = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        defer { relaunched.stopMonitoring() }
        for (id, level) in levels { XCTAssertEqual(relaunched.chosenNotifications(of: id), level, "Before the Hub answers") }
        let again = try XCTUnwrap(relaunched.hubMirrors.first)
        await again.sync()
        await again.reconcileLocalGroups()
        XCTAssertNil(again.error)
        relaunched.reload()
        for (id, level) in levels { XCTAssertEqual(relaunched.chosenNotifications(of: id), level, "After the Hub answers") }

        // The Hub keeps its levels when it starts again too.
        let restarted = Hub(root: root.appendingPathComponent("Studio"), messenger: nil)
        XCTAssertEqual(Set(try restarted.bots.groups(for: ada).compactMap(\.notifications)), [.mentions, .muted])

        // Settings lists them by name, with where each is kept, and changes one from there.
        let listed = relaunched.groupsWithOwnNotifications
        XCTAssertEqual(listed.map(\.name), ["CBK Dev", "Noodle Dev", "Release", "Security Incident"])
        XCTAssertEqual(listed.map(\.place), ["Studio", "Studio", "This Mac", "This Mac"])
        XCTAssertEqual(listed.map(\.level), [.muted, .mentions, .mentions, .all])
        relaunched.setNotifications(.muted, conversationID: here.id)
        XCTAssertEqual(relaunched.groupsWithOwnNotifications.last?.level, .muted)

        // Reset All puts every group on the default, here and on the Hub.
        relaunched.resetGroupNotifications()
        for _ in 0..<50 where try !onStudio().isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(try onStudio(), [])
        XCTAssertEqual(relaunched.groupsWithOwnNotifications, [])
        XCTAssertEqual(try f.repository.loadGroupNotifications().levels, [:])
        for id in levels.keys { XCTAssertNil(relaunched.chosenNotifications(of: id)) }
    }
}

/// What a bot of this Mac's says in a group kept here, with a joined Hub's bot in it, reaches the Hub's copy of the group
/// as soon as Noodle sees it, as in a group kept on the Hub, not only at the next sync.
@MainActor final class KeptGroupRelayStoreTests: XCTestCase {
    func testWhatThisMacsBotSaysInAGroupKeptHereReachesTheHubAtOnce() async throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-kept-group-relay-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let studio = Hub(root: root.appendingPathComponent("Studio"), messenger: nil)
        try studio.repository.prepare()
        let link = HubLinkService(hubName: "Studio", directory: root.appendingPathComponent("Studio/Link"),
                                  access: studio.access, profiles: studio.harnessProfiles, bots: studio.bots,
                                  connections: studio.connections, computers: studio.computers, browsers: studio.browsers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let plan = try studio.access.addPlan(named: "Family")
        studio.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan)
        let ada = try studio.access.addUser(named: "Ada")
        studio.access.move(ada, to: plan)
        await f.store.joinHub(try link.invite(ada).url().absoluteString)
        let mirror = try XCTUnwrap(f.store.hubMirrors.first)
        await mirror.sync()
        let alfred = try await mirror.createBot(LinkBotDraft(name: "Alfred", provider: "claude-code"))
        XCTAssertNil(mirror.error)
        f.store.reload()
        let release = try f.group([f.b.id, alfred.id], name: "Release")
        for _ in 0..<50 where !mirror.relays(conversation: release.id) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(mirror.owns(conversation: release.id), "The group stays this Mac's")
        let copy = try XCTUnwrap(mirror.remoteConversation(local: release.id))
        f.store.refreshTranscripts()

        // Grace, who runs here, answers in the group, as `messenger` writes it; nothing syncs with Studio meanwhile.
        let said = try f.repository.sendAgentMessage(agentID: f.b.id, conversationID: release.id, body: "The notes are drafted.")
        f.store.refreshTranscripts()
        func onStudio() throws -> Bool { try studio.repository.loadMessages(conversationID: copy).contains { $0.id == said.id } }
        for _ in 0..<50 where try !onStudio() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(try onStudio(), "Grace's message reached Studio's copy of the group")
    }
}
