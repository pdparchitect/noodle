// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import HubLink
import NoodleCore
import NoodleRuntimeSettings
import SwiftUI
import XCTest

/// Noodle's sidebar order in Pion: pins on top in the order pinned and kept across launches, an Unread section
/// when chosen, and the rest newest message first, with Investigations still by severity.
@MainActor final class SidebarTests: XCTestCase {
    func testSidebarToolIconsMatchThePageCornersWithoutAddingABackground() throws {
        var tool = try ToolConnection(name: "Test", endpoint: XCTUnwrap(URL(string: "https://example.org")))
        for round in [false, true] {
            let logo = ImageRenderer(content: Color.white.frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: round ? 22 : 0, style: .circular)))
            tool.iconData = try NSBitmapImageRep(cgImage: XCTUnwrap(logo.cgImage)).representation(using: .png, properties: [:])
            for sidebar in [false, true] {
                let icon = ImageRenderer(content: ToolConnectionIcon(connection: tool, size: 22, frameless: sidebar))
                let pixels = try NSBitmapImageRep(cgImage: XCTUnwrap(icon.cgImage))
                XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: 0, y: 0)).alphaComponent, 0, accuracy: 0.05)
                XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: 2, y: 2)).alphaComponent, round ? 0 : 1, accuracy: 0.1)
                XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: 11, y: 11)).alphaComponent, 1, accuracy: 0.05)
            }
        }
    }

    func testSharedSeverityBarsShowTheLevelAndNameTheMeasure() {
        let high = SeverityGlyph(severity: .high)
        XCTAssertEqual(high.barColor, .orange)
        XCTAssertEqual(high.label, "High severity")
        let risk = SeverityGlyph(severity: .high, measure: "risk")
        XCTAssertEqual(risk.label, "High risk")
        XCTAssertEqual(risk.barColor, high.barColor)
        XCTAssertEqual(SeverityGlyph(severity: .critical).barColor, .red)
        XCTAssertEqual(SeverityGlyph(severity: .medium).barColor, Color.primary.opacity(0.75))
        XCTAssertEqual(SeverityGlyph(severity: .low).barColor, Color.primary.opacity(0.75))
        XCTAssertEqual(SeverityGlyph(severity: .high, closed: true).barColor, Color.secondary.opacity(0.6))
        XCTAssertEqual(SeverityGlyph(severity: nil).label, "Severity unassessed")
    }

    func testSwitchingBetweenToolAndConversationRows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionSidebar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "PionSidebarSelection-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = PionModel(root: root, messenger: nil, isScripted: true, harnessDefaults: defaults)
        let window = WindowState()
        let id = UUID()

        window.selectSidebarItem(.conversation(id), in: model, fromKeyboard: true)
        XCTAssertEqual(window.sidebarItem(in: model), .conversation(id))
        XCTAssertTrue(window.selectedFromKeyboard)
        window.selectSidebarItem(.tool(id), in: model, fromKeyboard: false)
        XCTAssertEqual(window.sidebarItem(in: model), .tool(id))
        XCTAssertNil(model.selection)
        window.selectSidebarItem(.computer(id), in: model, fromKeyboard: true)
        XCTAssertEqual(window.sidebarItem(in: model), .computer(id))
        XCTAssertNil(window.selectedTool)
        XCTAssertNil(model.selection)
        window.selectSidebarItem(.tool(id), in: model, fromKeyboard: false)
        XCTAssertNil(window.selectedComputer)
        window.selectSidebarItem(.browser(id), in: model, fromKeyboard: false)
        XCTAssertEqual(window.sidebarItem(in: model), .browser(id))
        XCTAssertNil(window.selectedComputer)
        XCTAssertNil(window.selectedTool)
        XCTAssertNil(model.selection)
        window.selectSidebarItem(.appletCategory("data"), in: model, fromKeyboard: true)
        XCTAssertEqual(window.sidebarItem(in: model), .appletCategory("data"))
        XCTAssertNil(window.selectedBrowser)
        XCTAssertNil(model.selection)
        window.selectSidebarItem(.computer(id), in: model, fromKeyboard: false)
        XCTAssertNil(window.selectedAppletCategory)
        XCTAssertNil(window.selectedBrowser)
        window.selectSidebarItem(.browser(id), in: model, fromKeyboard: false)
        window.selectSidebarItem(.appletCategory("other"), in: model, fromKeyboard: false)
        XCTAssertEqual(window.sidebarItem(in: model), .appletCategory("other"))
        window.selectSidebarItem(.conversation(id), in: model, fromKeyboard: false)
        XCTAssertNil(window.selectedAppletCategory)
        XCTAssertNil(window.selectedTool)
        XCTAssertNil(window.selectedComputer)
        XCTAssertNil(window.selectedBrowser)
        XCTAssertEqual(model.selection, id)
        XCTAssertFalse(window.selectedFromKeyboard)
        window.selectSidebarItem(nil, in: model, fromKeyboard: true)
        XCTAssertNil(window.sidebarItem(in: model))
    }

    func testPinsSitOnTopAndTheRestIsNewestFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionSidebar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let blake = try model.createAgent(name: "Blake", description: nil, instructions: "", provider: .codex, model: nil)
        let averyChat = try XCTUnwrap(model.directConversation(of: avery))
        let blakeChat = try XCTUnwrap(model.directConversation(of: blake))
        let team = try model.createGroup(name: "Team", description: nil, members: [avery.id, blake.id])
        let case1 = try model.open(PionModel.Draft(title: "Beaconing laptop", lead: avery.id))
        model.selection = nil

        _ = try model.repository.sendAgentMessage(agentID: avery.id, conversationID: averyChat.id, body: "Old.", now: Date(timeIntervalSinceNow: -60))
        _ = try model.repository.sendAgentMessage(agentID: blake.id, conversationID: blakeChat.id, body: "New.", now: Date(timeIntervalSinceNow: -30))
        model.refresh()
        model.markRead(averyChat.id)
        model.markRead(blakeChat.id)

        var sections = model.sidebarSections(.newestFirst)
        XCTAssertEqual(sections.agents.map(\.id), [blakeChat.id, averyChat.id], "Newest message first")
        XCTAssertEqual(sections.groups.map(\.id), [team.id])
        XCTAssertEqual(sections.investigations.map(\.id), [case1.id])

        model.setPinned(true, team.id)
        model.setPinned(true, averyChat.id)
        sections = model.sidebarSections(.newestFirst)
        XCTAssertEqual(sections.pinned.map(\.id), [team.id, averyChat.id], "In the order pinned")
        XCTAssertEqual(sections.agents.map(\.id), [blakeChat.id])
        XCTAssertEqual(sections.groups, [])

        _ = try model.repository.sendAgentMessage(agentID: blake.id, conversationID: blakeChat.id, body: "Newer.")
        model.refresh()
        sections = model.sidebarSections(.unreadSection)
        XCTAssertEqual(sections.unread.map(\.id), [blakeChat.id])
        XCTAssertEqual(sections.agents, [])
        XCTAssertEqual(model.rowDetail(for: blakeChat, showing: .latestMessage), "Newer.")

        let reopened = PionModel(root: root, messenger: nil, isScripted: true)
        reopened.start()
        XCTAssertEqual(reopened.sidebarSections(.newestFirst).pinned.map(\.id), [team.id, averyChat.id], "Kept across launches")
        reopened.setPinned(false, team.id)
        XCTAssertFalse(reopened.isPinned(team.id))
    }

    /// As in Noodle: computers and the rest are pinned beside conversations, in any order, and stay pinned when the
    /// conversations are read again.
    func testPinsHoldMoreThanConversationsInAnyOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionPins-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let chat = try XCTUnwrap(model.directConversation(of: avery)).id
        let team = try model.createGroup(name: "Team", description: nil, members: [avery.id]).id
        let computer = UUID()
        for id in [chat, computer, team] { model.setPinned(true, id) }
        model.refresh()
        XCTAssertEqual(model.pins, [chat, computer, team])

        model.arrangePins([computer, team, chat])
        XCTAssertEqual(model.pins, [computer, team, chat])
        XCTAssertEqual(model.sidebarSections(.newestFirst).pinned.map(\.id), [team, chat])
        // Archived, it is not among those shown, and keeps its place.
        model.setGroupArchived(true, id: team)
        model.arrangePins([chat, computer])
        model.setGroupArchived(false, id: team)

        let reopened = PionModel(root: root, messenger: nil, isScripted: true)
        reopened.start()
        XCTAssertEqual(reopened.pins, [chat, team, computer], "Kept across launches")
    }

    func testSearchFindsNamesFirstThenMessages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionSearch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let blake = try model.createAgent(name: "Blake", description: "Beacon hunting", instructions: "", provider: .codex, model: nil)
        let chat = try XCTUnwrap(model.directConversation(of: avery))
        let investigation = try model.open(PionModel.Draft(title: "Beaconing laptop", lead: avery.id))
        _ = try model.repository.sendAgentMessage(agentID: avery.id, conversationID: chat.id, body: "Saw a **beacon** to 10.0.0.9.")
        model.refresh()

        let finder = MentionFinder()
        finder.delay = .zero
        model.findMentions("beacon", with: finder)
        let names = try XCTUnwrap(model.sidebarSearch("beacon", showingAll: true, mentions: finder))
        XCTAssertTrue(names.isFindingMentions, "As in Noodle, what was said is found off the main thread")
        XCTAssertEqual(names.investigations.map(\.id), [investigation.id], "Names at once")
        XCTAssertFalse(names.isEmpty)
        await finder.task?.value
        let search = try XCTUnwrap(model.sidebarSearch("beacon", showingAll: true, mentions: finder))
        XCTAssertFalse(search.isFindingMentions)
        XCTAssertEqual(search.investigations.map(\.id), [investigation.id], "By title")
        XCTAssertEqual(search.agents.map(\.id), [try XCTUnwrap(model.directConversation(of: blake)).id], "By description")
        let mention = try XCTUnwrap(search.mentions.first { $0.conversationID == chat.id })
        XCTAssertEqual(mention.snippet, "Saw a beacon to 10.0.0.9.", "Without its markdown")
        XCTAssertNil(model.sidebarSearch("  ", showingAll: false, mentions: finder))
    }

    /// As in Noodle: a message opened from search or a notification is where its transcript opens, even one not on
    /// screen yet, and the latest message is the bottom, which keeps following new replies. Places outlast a launch.
    func testAnOpenedMessageIsWhereTheTranscriptOpensAndPlacesAreKept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionReveal-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        let chat = try XCTUnwrap(model.directConversation(of: avery))
        let first = try model.repository.sendAgentMessage(agentID: avery.id, conversationID: chat.id, body: "First.")
        let latest = try model.repository.sendAgentMessage(agentID: avery.id, conversationID: chat.id, body: "Latest.")
        model.refresh()

        model.revealMessage(first.id, in: chat.id)
        XCTAssertEqual(model.transcriptViewport(for: chat.id), TranscriptViewport(isAtBottom: false, messageID: first.id))
        model.revealMessage(latest.id, in: chat.id)
        XCTAssertEqual(model.transcriptViewport(for: chat.id), TranscriptViewport())

        model.saveTranscriptViewport(TranscriptViewport(offset: 40, isAtBottom: false, messageID: first.id), for: chat.id)
        let reopened = PionModel(root: root, messenger: nil, isScripted: true)
        reopened.start()
        XCTAssertEqual(reopened.transcriptViewport(for: chat.id).messageID, first.id)
    }

    /// As in Noodle: a name kept from before names had a limit shows its first line, shortened when long.
    func testTitlesShowANamesFirstLineShortened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PionSidebar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        let avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        var group = try model.createGroup(name: "Team", description: nil, members: [avery.id])
        group.displayName = "Night shift\nsecond line"
        try model.repository.updateConversation(group)
        model.refresh()
        XCTAssertEqual(model.title(of: try XCTUnwrap(model.conversation(group.id))), "Night shift")
        group.displayName = String(repeating: "a", count: 300)
        try model.repository.updateConversation(group)
        model.refresh()
        XCTAssertEqual(model.title(of: try XCTUnwrap(model.conversation(group.id))), ConversationName.display(group.displayName))
        XCTAssertLessThan(model.title(of: group).count, 300)
    }
}


extension PionModel {
    /// The sidebar's search once what was said has been found.
    func searched(_ text: String) async -> SidebarSearch? {
        let finder = MentionFinder()
        finder.delay = .zero
        findMentions(text, with: finder)
        await finder.task?.value
        return sidebarSearch(text, showingAll: true, mentions: finder)
    }
}
