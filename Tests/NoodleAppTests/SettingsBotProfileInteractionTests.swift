// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
import NoodleCore
import NoodleToolConnections
@testable import Noodle
@testable import NoodleRuntimeSettings

@MainActor final class SettingsBotProfileInteractionTests: HiddenViewTests {
    func testToolPageOpensProfilesFromAssignmentsAndAlertsAndOnlyRemoveUnassigns() async throws {
        let f = try fixture(), feed = FeedAdapter()
        let controller = f.store.connectionsController
        var account = try ToolConnection(name: "Alerts", endpoint: XCTUnwrap(URL(string: "https://example.com/mcp")))
        account.adapter = "feed"
        controller.serve(["feed": feed])
        await controller.service.useAdapters(["feed": feed])
        try controller.save(account)
        try controller.assign([account.id], to: f.a)
        controller.start(agents: [f.a, f.b])
        await controller.readSignIns()
        let now = Date()
        await controller.checkWatched(at: now) { _, _ in }
        feed.found = [ServiceAlert(id: "alert", time: now.addingTimeInterval(60))]
        await controller.checkWatched(at: now.addingTimeInterval(300)) { _, _ in }

        let page = host(ToolPage(controller: controller, connectionID: account.id, profileButton: { agent, label in
            AnyView(AgentProfileButton(agent: agent, label: label).environment(f.store))
        }))
        let window = try XCTUnwrap(page.window)
        window.orderFront(nil)
        _ = try await control("Found 1 new alert", in: page)
        let profiles = elements(page).filter { matches("Show profile for Ada", node: $0) }
        XCTAssertEqual(profiles.count, 2)
        for button in profiles {
            let profile = try await openProfile(button, in: page)
            let message = try await control("Direct Message", in: profile)
            XCTAssertTrue(enabled(message))
            press(try await control("Close bot profile", in: profile))
            try await wait { profile.window?.isVisible != true }
        }
        XCTAssertEqual(controller.holders(of: account).map(\.id), [f.a.id])
        press(try await control("Remove Ada", in: page))
        XCTAssertTrue(controller.holders(of: account).isEmpty)

        // The original recipient changed names and someone else took the old name.
        var renamed = f.a, replacement = f.b
        renamed.displayName = "New name"
        replacement.displayName = f.a.displayName
        controller.start(agents: [replacement, renamed])
        let previous = try await openProfile("New name", in: page)
        _ = try await control("New name", in: previous)
        previous.window?.close()
        window.close()
    }

    func testProfilesInBotsSettingsOpenTheCorrectEditorAndRefreshAfterSave() async throws {
        let f = try fixture()
        let description = "Researches technical questions and turns findings into practical next steps."
        _ = try f.repository.updateAgent(f.a, displayName: f.a.displayName,
            harnessIdentifier: f.a.harnessIdentifier, modelIdentifier: nil, reasoningEffort: nil,
            publicDescription: description, avatarSymbolName: "lightbulb.fill", avatarColorIndex: 2)
        f.store.reload()
        let settings = hostSettings(f)
        let window = try XCTUnwrap(settings.window)
        window.orderFront(nil)

        let heading = try await control("About heartbeats", in: settings)
        press(heading)
        var info: NSView?
        try await wait {
            info = NSApp.windows.filter { $0.isVisible && $0 !== window && $0.sheetParent == nil }
                .compactMap(\.contentView).first {
                    self.elements($0).contains { self.labels($0).contains { $0.contains("Heartbeats run only while the bot is idle") } }
                }
            return info != nil
        }
        let explanation = try XCTUnwrap(info)
        if let directory = ProcessInfo.processInfo.environment["NOODLE_SETTINGS_PROFILE_SCREENSHOT_DIRECTORY"] {
            try snapshot(explanation, to: directory, name: "heartbeat-explanation")
        }
        press(heading)
        try await wait { explanation.window?.isVisible != true }

        let profile = try await openProfile("Ada", in: settings)
        _ = try await control(description, in: profile)
        if let directory = ProcessInfo.processInfo.environment["NOODLE_SETTINGS_PROFILE_SCREENSHOT_DIRECTORY"] {
            try snapshot(settings, to: directory, name: "bots")
            try snapshot(profile, to: directory, name: "profile")
        }
        let message = try await control("Direct Message", in: profile)
        XCTAssertTrue(enabled(message))
        press(try await control("Edit Bot", in: profile))
        try await wait { !window.sheets.isEmpty }
        XCTAssertFalse(profile.window?.isVisible == true)
        let editor = try XCTUnwrap(window.sheets.first?.contentView)
        let field = try await nameField(in: editor, name: "Ada")
        edit(field, text: "Ada Updated")
        press(try await control("Save", in: editor))
        try await wait { window.sheets.isEmpty && f.store.agents.contains { $0.displayName == "Ada Updated" } }
        XCTAssertEqual(try f.repository.loadAgents().first { $0.id == f.a.id }?.displayName, "Ada Updated")
        XCTAssertEqual(try f.repository.loadAgents().first { $0.id == f.b.id }?.displayName, "Grace")

        let updated = try await openProfile("Ada Updated", in: settings)
        _ = try await control("Ada Updated", in: updated)
        press(try await control("Close bot profile", in: updated))
        try await wait { updated.window?.isVisible != true }
        let other = try await openProfile("Grace", in: settings)
        _ = try await control("Grace", in: other)
        press(try await control("Close bot profile", in: other))
        try await wait { other.window?.isVisible != true }
        window.close()
    }

    func testGroupProfilesOpenFromSettingsAndFromTheConversation() async throws {
        let f = try fixture(), group = try f.group()
        let settings = host(GroupsSettingsView().environment(f.store).preferredColorScheme(.dark))
        let window = try XCTUnwrap(settings.window)
        window.orderFront(nil)
        press(try await control("Show profile for Project", in: settings))
        var popover: NSView?
        try await wait {
            popover = NSApp.windows.filter { $0.isVisible && $0 !== window && $0.sheetParent == nil }
                .compactMap(\.contentView).first { self.hasControl("Close group profile", in: $0) }
            return popover != nil
        }
        let profile = try XCTUnwrap(popover)
        _ = try await control("Open Conversation", in: profile)
        press(try await control("Edit Group", in: profile))
        try await wait { !window.sheets.isEmpty }
        let editor = try XCTUnwrap(window.sheets.first?.contentView)
        _ = try await control("Group Info", in: editor)
        press(try await control("Cancel", in: editor))
        try await wait { window.sheets.isEmpty }
        window.close()

        let chat = host(ChatView(conversation: group, attachmentPreview: AttachmentPreviewController()).environment(f.store))
        let chatWindow = try XCTUnwrap(chat.window)
        chatWindow.orderFront(nil)
        press(try await control("Show Project's profile", in: chat))
        try await wait { !chatWindow.sheets.isEmpty }
        let sheet = try XCTUnwrap(chatWindow.sheets.first?.contentView)
        _ = try await control("Close group profile", in: sheet)
        XCTAssertFalse(hasControl("Open Conversation", in: sheet), "Already in the conversation")
        press(try await control("Edit Group", in: sheet))
        try await wait { chatWindow.sheets.isEmpty && f.store.groupBeingEdited?.id == group.id }
        chatWindow.close()
    }

    func testMessageFocusesTheMatchingConversationEvenWithHeartbeatsDisabled() async throws {
        let f = try fixture()
        f.runtime.runtime.configureHeartbeats(enabled: false)
        f.store.selectedConversationID = f.directB.id
        let conversation = host(Color.clear.background(ConversationWindowHost(
            registry: f.store.conversationWindows, conversationID: f.directA.id, markRead: { _ in }
        )))
        let conversationWindow = try XCTUnwrap(conversation.window)
        let settings = hostSettings(f)
        let settingsWindow = try XCTUnwrap(settings.window)
        settingsWindow.orderFront(nil)
        let heartbeat = try await control("Heartbeat for Ada", in: settings)
        XCTAssertFalse(enabled(heartbeat))

        let profile = try await openProfile("Ada", in: settings)
        XCTAssertFalse(conversationWindow.isVisible)
        press(try await control("Direct Message", in: profile))
        try await wait { conversationWindow.isVisible }
        XCTAssertFalse(profile.window?.isVisible == true)
        XCTAssertEqual(f.store.selectedConversationID, f.directB.id)
        XCTAssertTrue(f.store.messages(for: f.directA).isEmpty)
        XCTAssertTrue(f.runtime.factory.processes.isEmpty, "Opening a profile or chat must not wake the agent")
        settingsWindow.close()
        conversationWindow.close()
    }

    /// An archived bot's picture stays in its row, grayed, and opens a profile that offers only Unarchive and Delete.
    func testAnArchivedBotsPictureOffersOnlyUnarchiveAndDelete() async throws {
        let f = try fixture()
        XCTAssertTrue(f.store.setArchived(true, agentID: f.a.id))
        let settings = hostSettings(f)
        settings.window?.orderFront(nil)
        let profile = try await openProfile(f.a.displayName, in: settings)
        _ = try await control("Delete Bot", in: profile)
        XCTAssertFalse(hasControl("Direct Message", in: profile))
        press(try await control("Unarchive Bot", in: profile))
        try await wait { f.store.agents.first { $0.id == f.a.id }?.archivedAt == nil }
        profile.window?.close()
        settings.window?.close()
    }

    /// An archived group's picture opens a profile that offers only Unarchive and Delete, as an archived bot's does.
    func testAnArchivedGroupsPictureOffersOnlyUnarchiveAndDelete() async throws {
        let f = try fixture(), group = try f.group()
        XCTAssertTrue(f.store.setArchived(true, conversationID: group.id))
        let settings = host(GroupsSettingsView().environment(f.store).preferredColorScheme(.dark))
        let window = try XCTUnwrap(settings.window)
        window.orderFront(nil)
        press(try await control("Show profile for Project", in: settings))
        var popover: NSView?
        try await wait {
            popover = NSApp.windows.filter { $0.isVisible && $0 !== window && $0.sheetParent == nil }
                .compactMap(\.contentView).first { self.hasControl("Close group profile", in: $0) }
            return popover != nil
        }
        let profile = try XCTUnwrap(popover)
        _ = try await control("Delete Group", in: profile)
        XCTAssertFalse(hasControl("Edit Group", in: profile))
        press(try await control("Unarchive Group", in: profile))
        try await wait { f.store.conversations.first { $0.id == group.id }?.archivedAt == nil }
        profile.window?.close()
        window.close()
    }

    private func hostSettings(_ f: StoreFixture) -> NSView {
        host(BotsSettingsView(store: f.store).environment(f.store).preferredColorScheme(.dark))
    }

    private func snapshot(_ view: NSView, to directory: String, name: String) throws {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }

    private func openProfile(_ name: String, in settings: NSView) async throws -> NSView {
        let button = try await control("Show profile for \(name)", in: settings)
        return try await openProfile(button, in: settings)
    }

    private func openProfile(_ button: NSObject, in settings: NSView) async throws -> NSView {
        XCTAssertTrue(enabled(button))
        press(button)
        var content: NSView?
        try await wait {
            content = NSApp.windows.filter { $0.isVisible && $0 !== settings.window && $0.sheetParent == nil }
                .compactMap(\.contentView).first { self.hasControl("Close bot profile", in: $0) }
            return content != nil
        }
        return try XCTUnwrap(content)
    }
}
