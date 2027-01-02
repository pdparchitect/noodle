// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Observation
import SwiftUI
import XCTest
import NoodleCore
@testable import Noodle
@testable import NoodleRuntime

@MainActor final class ConversationWindowTests: XCTestCase {
    private func fixture() throws -> (NoodleStore, BotConversation, BotConversation) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-windows-\(UUID())")
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Window Bot")
        let group = try repository.createGroup(named: "Window Group", participantIDs: [bot.agent.id], existingAgents: [bot.agent])
        let suite = "noodle-window-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(homeDirectory: root,
            applicationsDirectory: root, executableSearchDirectories: [], applicationBundleURL: root), defaults: defaults)
        let store = NoodleStore(repository: repository, runtime: runtime, connectsServices: false)
        XCTAssertTrue(store.storageReady, store.errorMessage ?? "Storage failed")
        addTeardownBlock { @MainActor in
            store.stopMonitoring()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return (store, bot.conversation, group)
    }

    func testSendAndPasteTargetDisplayedConversationWhileMainSelectionChanges() throws {
        let (store, direct, group) = try fixture()
        store.selectedConversationID = direct.id
        store.setDraft("Direct draft", for: direct.id)
        store.setDraft("Group draft", for: group.id)
        let file = store.repository.rootURL.appendingPathComponent("Fixture.txt")
        try Data("An attachment".utf8).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([file as NSURL]))
        XCTAssertTrue(store.importAttachmentsFromPasteboard(into: group.id, pasteboard: board))
        XCTAssertTrue(store.pendingAttachments(for: direct.id).isEmpty)
        let attachment = try XCTUnwrap(store.pendingAttachments(for: group.id).first)

        store.sendDraft(to: group.id)
        let sent = try XCTUnwrap(store.messages(for: group).last)
        XCTAssertEqual(sent.conversationID, group.id)
        XCTAssertEqual(sent.body, "Group draft")
        XCTAssertEqual(sent.attachments, [attachment.id])
        XCTAssertEqual(store.draft(for: direct.id), "Direct draft")
        XCTAssertTrue(store.draft(for: group.id).isEmpty)
        XCTAssertTrue(store.pendingAttachments(for: group.id).isEmpty)
        XCTAssertEqual(store.selectedConversationID, direct.id)
        let count = store.messages(for: group).count
        store.sendDraft(to: group.id)
        XCTAssertEqual(store.messages(for: group).count, count, "The other window must not resend a cleared draft")

        store.selectedConversationID = group.id
        store.sendDraft(to: direct.id)
        XCTAssertEqual(store.messages(for: direct).last?.body, "Direct draft")
        XCTAssertEqual(store.selectedConversationID, group.id)
    }

    func testIncomingMessagesAndGroupEditsInvalidateBothReaders() throws {
        let (store, direct, group) = try fixture()
        let first = expectation(description: "Main reader updated")
        let second = expectation(description: "Separate reader updated")
        for changed in [first, second] {
            withObservationTracking {
                _ = store.messages(for: group)
            } onChange: { changed.fulfill() }
        }
        let reply = ChatMessage(conversationID: group.id, author: .agent(direct.participantIDs[0]),
            body: "Shared reply", delivery: .delivered)
        try store.repository.append(reply)
        store.refreshTranscripts()
        wait(for: [first, second], timeout: 1)
        XCTAssertTrue(store.messages(for: group).contains { $0.id == reply.id })
        XCTAssertTrue(store.updateGroup(group, named: "Renamed Group", publicDescription: "Shared details",
            participantIDs: Set(group.participantIDs)))
        XCTAssertEqual(store.conversations.first { $0.id == group.id }?.displayName, "Renamed Group")
        XCTAssertTrue(store.delete(group))
        store.sendDraft(to: group.id)
        XCTAssertFalse(store.conversations.contains { $0.id == group.id })
    }

    func testConversationWindowFollowsTheSystemAppearanceUnlessAWallpaperIsShown() async throws {
        let (store, _, group) = try fixture()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 700),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ConversationWindowView(conversationID: group.id).environment(store))
        window.contentView?.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        defer { window.close(); window.contentView = nil }
        func conversation() throws -> BotConversation { try XCTUnwrap(store.conversations.first { $0.id == group.id }) }

        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(window.appearance, "The default canvas must follow the system appearance")
        try await store.setBackground(ConversationBackground(preset: .ocean), imageData: nil, for: conversation())
        for _ in 0..<200 where window.appearance?.name != .darkAqua { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(window.appearance?.name, .darkAqua, "A wallpaper keeps the window dark")
        // The whole window crossfades rather than snapping to black under the wallpaper fading in.
        let frameLayer = try XCTUnwrap(window.contentView?.superview?.layer)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertFalse((frameLayer.animationKeys() ?? []).isEmpty, "The appearance change must crossfade")
        }
        try await store.setBackground(ConversationBackground(), imageData: nil, for: conversation())
        for _ in 0..<200 where window.appearance != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(window.appearance)
    }

    func testOpeningOrPresentingAConversationWindowFocusesItsComposer() async throws {
        let (store, _, group) = try fixture()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 700),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ConversationWindowView(conversationID: group.id)
            .environment(store).preferredColorScheme(.dark))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close(); window.contentView = nil }
        func editor(in view: NSView?) -> ComposerTextView? {
            if let editor = view as? ComposerTextView { return editor }
            return view?.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        for _ in 0..<200 where window.firstResponder !== editor(in: window.contentView) || editor(in: window.contentView) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let composer = try XCTUnwrap(editor(in: window.contentView))
        XCTAssertTrue(window.firstResponder === composer, "A new conversation window must start in its input")
        // Presenting a window that is already open returns to the input too.
        XCTAssertTrue(window.makeFirstResponder(nil))
        NotificationCenter.default.post(name: .focusConversationComposer, object: group.id)
        for _ in 0..<200 where window.firstResponder !== composer { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(window.firstResponder === composer)
    }

    func testTwoMountedChatViewsSynchronizeDraftsAndKeepIndependentEditors() async throws {
        let (store, direct, group) = try fixture()
        store.selectedConversationID = direct.id
        func window() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 700),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ConversationWindowView(conversationID: group.id)
                .environment(store).preferredColorScheme(.dark))
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }
        let main = window(), separate = window()
        defer { main.close(); separate.close(); main.contentView = nil; separate.contentView = nil }
        func editor(in view: NSView?) -> ComposerTextView? {
            if let editor = view as? ComposerTextView { return editor }
            return view?.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        for _ in 0..<100 where editor(in: main.contentView) == nil || editor(in: separate.contentView) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let first = try XCTUnwrap(editor(in: main.contentView))
        let second = try XCTUnwrap(editor(in: separate.contentView))
        XCTAssertFalse(first === second)
        first.string = "Written in the first window"
        first.didChangeText()
        for _ in 0..<100 where second.string != first.string { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(second.string, "Written in the first window")
        XCTAssertEqual(store.draft(for: direct.id), "")
        second.string = "Edited in the second window"
        second.didChangeText()
        for _ in 0..<100 where first.string != second.string { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(first.string, "Edited in the second window")
        second.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        for _ in 0..<100 where !first.string.isEmpty || !second.string.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.messages(for: group).last?.body, "Edited in the second window")
        XCTAssertTrue(first.string.isEmpty)
        XCTAssertTrue(second.string.isEmpty)
        XCTAssertTrue(store.messages(for: direct).isEmpty)
    }

    func testRapidConversationSwitchesPreserveTheFocusedComposerAndDraftDestination() async throws {
        let (store, direct, group) = try fixture()
        store.selectedConversationID = direct.id
        store.setDraft("Direct draft", for: direct.id)
        store.setDraft("Group draft", for: group.id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 700),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SwitchingChatFixture(store: store))
        defer { window.close(); window.contentView = nil }
        func editor(in view: NSView?) -> ComposerTextView? {
            if let editor = view as? ComposerTextView { return editor }
            return view?.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        for _ in 0..<100 where editor(in: window.contentView) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let originalEditor = try XCTUnwrap(editor(in: window.contentView))
        XCTAssertTrue(window.makeFirstResponder(originalEditor))
        for index in 0..<20 {
            let selected = index.isMultiple(of: 2) ? group : direct
            store.selectedConversationID = selected.id
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertTrue(editor(in: window.contentView) === originalEditor)
            XCTAssertTrue(window.firstResponder === originalEditor)
            XCTAssertEqual(originalEditor.string, store.draft(for: selected.id))
        }
        originalEditor.string = "Edited after rapid navigation"
        originalEditor.didChangeText()
        XCTAssertEqual(store.draft(for: direct.id), originalEditor.string)
        XCTAssertEqual(store.draft(for: group.id), "Group draft")
    }

    func testWindowRegistryRemovesClosedWindowsAndTracksMainSelection() {
        let registry = ConversationWindowRegistry()
        let firstID = UUID(), nextID = UUID()
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = ConversationWindowHost.Probe(registry: registry)
        host.conversationID = firstID
        window.contentView = host
        XCTAssertTrue(registry.focus(firstID))
        host.conversationID = nextID
        XCTAssertFalse(registry.focus(firstID))
        XCTAssertTrue(registry.focus(nextID))
        window.close()
        XCTAssertFalse(registry.focus(nextID))
    }

    func testConversationInteractionClearsAndPersistsUnreadWithoutChangingSelection() throws {
        let (store, direct, group) = try fixture()
        store.selectedConversationID = direct.id
        let main = mount(direct.id, in: store.conversationWindows, isMain: true)
        let separate = mount(group.id, in: store.conversationWindows)
        defer { main.close(); separate.close() }
        let interactions: [NSEvent.EventType] = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .keyDown, .scrollWheel, .magnify, .smartMagnify, .rotate, .swipe, .pressure
        ]
        for window in [main, separate] {
            let host = try XCTUnwrap(window.contentView as? ConversationWindowHost.Probe)
            host.markRead = store.markConversationRead
            let conversationID = try XCTUnwrap(host.conversationID)
            let otherID = conversationID == direct.id ? group.id : direct.id
            for type in interactions {
                for conversation in [direct, group] {
                    try store.repository.append(ChatMessage(conversationID: conversation.id,
                        author: .agent(direct.participantIDs[0]), body: "Unread reply", delivery: .delivered))
                }
                store.refreshTranscripts()
                XCTAssertEqual(store.unreadConversationIDs, [direct.id, group.id])
                host.handleInteraction(ConversationInteractionEvent(type: type, window: window))
                XCTAssertEqual(store.unreadConversationIDs, [otherID], "\(type)")
                XCTAssertEqual(try store.repository.loadUnreadConversationIDs(), [otherID])
                XCTAssertEqual(NSApplication.shared.dockTile.badgeLabel, "1")
                XCTAssertEqual(store.selectedConversationID, direct.id)
                store.refreshTranscripts()
                XCTAssertEqual(store.unreadConversationIDs, [otherID], "Refreshing must preserve read state")
            }
        }
    }

    func testInteractionIgnoresOtherWindowsPassiveEventsAndClosedOrDetachedHosts() throws {
        let registry = ConversationWindowRegistry(fileURL: sessionURL())
        let window = mount(UUID(), in: registry)
        let other = mount(UUID(), in: registry)
        defer { window.close(); other.close() }
        let host = try XCTUnwrap(window.contentView as? ConversationWindowHost.Probe)
        var read: [UUID?] = []
        host.markRead = { read.append($0) }
        host.handleInteraction(ConversationInteractionEvent(type: .keyDown, window: other))
        for type: NSEvent.EventType in [.mouseMoved, .mouseEntered, .mouseExited, .flagsChanged, .applicationDefined] {
            host.handleInteraction(ConversationInteractionEvent(type: type, window: window))
        }
        XCTAssertTrue(read.isEmpty)
        let nextID = UUID()
        host.conversationID = nextID
        host.handleInteraction(ConversationInteractionEvent(type: .leftMouseDown, window: window))
        XCTAssertEqual(read, [nextID], "Input must follow the currently displayed conversation")
        read.removeAll()
        window.close()
        host.handleInteraction(ConversationInteractionEvent(type: .keyDown, window: window))
        XCTAssertTrue(read.isEmpty)
        window.contentView = nil
        host.handleInteraction(ConversationInteractionEvent(type: .scrollWheel, window: window))
        XCTAssertTrue(read.isEmpty)
    }

    func testLocalInteractionMonitorPreservesKeyboardDeliveryAndDetachesWithHost() throws {
        let registry = ConversationWindowRegistry(fileURL: sessionURL())
        let id = UUID()
        let window = ConversationInputWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = ConversationWindowHost.Probe(registry: registry)
        host.conversationID = id
        host.isMainWindow = true
        window.contentView = host
        XCTAssertTrue(registry.focus(id))
        var read: [UUID?] = []
        host.markRead = { read.append($0) }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        NSApplication.shared.sendEvent(event)
        XCTAssertEqual(read, [id])
        XCTAssertEqual(window.receivedEvent?.type, .keyDown, "Reading must not consume the input")
        XCTAssertEqual(window.receivedEvent?.characters, "a")
        read.removeAll()
        window.contentView = nil
        NSApplication.shared.sendEvent(event)
        XCTAssertTrue(read.isEmpty)
    }

    private func sessionURL() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-window-session-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("conversation-windows.json")
    }

    private func mount(_ id: UUID, in registry: ConversationWindowRegistry, isMain: Bool = false) -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 80, y: 80, width: 620, height: 510),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = ConversationWindowHost.Probe(registry: registry)
        host.conversationID = id
        host.isMainWindow = isMain
        window.contentView = host
        host.updateWindow()
        return window
    }

    func testReturningAPopoutSelectsItInTheMainWindowAndClosesItsOwnWindow() throws {
        let (store, bot, group) = try fixture()
        store.selectedConversationID = group.id
        let main = mount(group.id, in: store.conversationWindows, isMain: true)
        let popout = mount(bot.id, in: store.conversationWindows)
        popout.orderFront(nil)
        store.returnConversationToMainWindow(bot.id)
        XCTAssertEqual(store.selectedConversationID, bot.id)
        XCTAssertFalse(popout.isVisible)
        XCTAssertFalse(store.conversationWindows.focus(bot.id, separateOnly: true))
        XCTAssertTrue(main.isVisible)
        main.close()
    }

    func testReturningAFloatingPanelEndsFloatingModeAndReopensAClosedMainWindow() throws {
        let (store, bot, _) = try fixture()
        var reopened = 0
        store.conversationWindows.openMainWindow = { reopened += 1 }
        let floating = FloatingConversations.shared
        let panel = FloatingConversationPanels.shared.show(bot.id, frame: NSRect(x: 0, y: 0, width: 420, height: 560)) { _ in }
        addTeardownBlock { @MainActor in panel.close(); floating.set(false, for: bot.id) }
        store.returnConversationToMainWindow(bot.id)
        XCTAssertEqual(store.selectedConversationID, bot.id)
        XCTAssertNil(FloatingConversationPanels.shared.panel(for: bot.id))
        XCTAssertFalse(floating.contains(bot.id))
        XCTAssertEqual(reopened, 1, "With the main window closed, returning must open it again")
    }

    func testNotificationClickSelectsItsConversationEvenWithTheMainWindowClosed() throws {
        let (store, bot, group) = try fixture()
        store.selectedConversationID = group.id
        var reopened = 0
        store.conversationWindows.openMainWindow = { reopened += 1 }
        let popout = mount(group.id, in: store.conversationWindows)
        defer { popout.close() }
        store.openNotification(conversationID: bot.id, messageID: nil)
        XCTAssertEqual(store.selectedConversationID, bot.id)
        XCTAssertEqual(reopened, 1, "With only another chat's window open, the main window must open on the notified chat")
        popout.close()
        // A notification that launches the app arrives before any window exists.
        store.openNotification(conversationID: group.id, messageID: nil)
        XCTAssertEqual(store.selectedConversationID, group.id)
    }

    func testNotificationClickOpensTheTranscriptAtItsMessage() throws {
        let (store, bot, _) = try fixture()
        let agentID = bot.participantIDs[0]
        let replies = try (0..<3).map { index in
            let reply = ChatMessage(conversationID: bot.id, author: .agent(agentID), body: "Reply \(index)", delivery: .delivered)
            try store.repository.append(reply)
            return reply
        }
        store.refreshTranscripts()
        store.openNotification(conversationID: bot.id, messageID: replies[1].id)
        XCTAssertEqual(store.transcriptViewport(for: bot), TranscriptViewport(isAtBottom: false, messageID: replies[1].id))
        // The latest message is the bottom, which keeps following new replies.
        store.openNotification(conversationID: bot.id, messageID: replies[2].id)
        XCTAssertEqual(store.transcriptViewport(for: bot), TranscriptViewport())
    }

    func testFloatingPanelAndSeparateWindowBothCarryTheReturnButtonInTheirTitlebar() async throws {
        let (store, bot, _) = try fixture()
        func labels(floating: Bool) async throws -> [String] {
            let window: NSWindow = floating
                ? FloatingConversationPanel.make(frame: NSRect(x: 0, y: 0, width: 420, height: 560))
                : NSWindow(contentRect: .init(x: 0, y: 0, width: 620, height: 510),
                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ConversationWindowView(conversationID: bot.id,
                isFloatingPanel: floating).environment(store))
            window.orderFront(nil)
            defer { window.close() }
            for _ in 0..<100 where window.toolbar?.items.contains(where: { $0.label == "Show in Main Window" }) != true {
                try await Task.sleep(for: .milliseconds(20))
            }
            return window.toolbar?.items.map(\.label) ?? []
        }
        let floating = try await labels(floating: true), separate = try await labels(floating: false)
        XCTAssertTrue(floating.contains("Show in Main Window"), "\(floating)")
        XCTAssertTrue(separate.contains("Show in Main Window"), "\(separate)")
    }

    func testFloatingToolbarOnlyStartsPointingOnTheCrosshair() async throws {
        let (store, bot, _) = try fixture()
        // Keep the real SwiftUI toolbar but stop at window dispatch so a titlebar press
        // cannot start a native tracking loop while the test is sending events.
        let window = ConversationInputWindow(contentRect: .init(x: 0, y: 0, width: 1050, height: 560),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: ConversationWindowView(conversationID: bot.id,
            isFloatingPanel: true).environment(store))
        window.orderFront(nil)
        defer { window.close() }
        func control<T: NSButton>(_ type: T.Type, in view: NSView) -> T? {
            if let button = view as? T { return button }
            for child in view.subviews {
                if let button = control(type, in: child) { return button }
            }
            return nil
        }
        let frame = try XCTUnwrap(window.contentView?.superview)
        for _ in 0..<100 where control(PointButton.self, in: frame) == nil || control(DesktopCircleButton.self, in: frame) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        frame.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(control(PointButton.self, in: frame))
        let circle = try XCTUnwrap(control(DesktopCircleButton.self, in: frame))
        let circleRect = circle.convert(circle.bounds, to: nil)
        var circleStarts = [Bool]()
        circle.start = { circleStarts.append($0) }
        var starts = 0
        button.start = { _ in starts += 1 }
        let rect = button.convert(button.bounds, to: nil)
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let beside = NSPoint(x: center.x + (circleRect.midX < center.x ? 28 : -28), y: center.y)
        try window.press(beside)
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(window.receivedEvent?.locationInWindow, beside)
        XCTAssertEqual(rect.size, NSSize(width: 36, height: 28))
        try window.press(NSPoint(x: circleRect.midX, y: circleRect.midY))
        XCTAssertEqual(circleStarts, [true])
        XCTAssertEqual(starts, 0)
        circle.activateButton()
        try window.press(center)
        XCTAssertEqual(circleStarts, [true, false])
        XCTAssertEqual(starts, 1)
        XCTAssertNil(window.receivedEvent)
    }

    func testPointButtonPassesThroughPressesOnAnOverlappingControl() throws {
        let window = ConversationInputWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let button = PointButton(frame: NSRect(x: 282, y: 16, width: 36, height: 28))
        content.addSubview(button)
        var starts = 0
        button.start = { _ in starts += 1 }
        content.addSubview(NSButton(frame: button.frame))
        let center = NSPoint(x: button.frame.midX, y: button.frame.midY)
        try window.press(center)
        XCTAssertEqual(window.receivedEvent?.locationInWindow, center)
        XCTAssertEqual(starts, 0)
    }

    func testPointingIsOnlyInFloatingConversations() async throws {
        let (store, bot, _) = try fixture()
        store.selectedConversationID = bot.id
        func hasButton(_ view: NSView) -> Bool {
            view is PointButton || view.subviews.contains { hasButton($0) }
        }
        func count<V: View>(_ view: V, waitingFor label: String?) async throws -> Int {
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1050, height: 680),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view.environment(store))
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            if let label {
                for _ in 0..<100 where window.toolbar?.items.contains(where: { $0.label == label }) != true {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertTrue(window.toolbar?.items.contains(where: { $0.label == label }) == true, "Missing \(label)")
            }
            let controls = (window.toolbar?.items ?? []).compactMap(\.view) + [host]
            return controls.filter { hasButton($0) }.count
        }
        let floating = try await count(ConversationWindowView(conversationID: bot.id, isFloatingPanel: true),
                                       waitingFor: "Show in Main Window")
        let separate = try await count(ConversationWindowView(conversationID: bot.id), waitingFor: "Show in Main Window")
        let column = try await count(ColumnHeader(conversation: bot, isFocused: true, kickRequest: .constant(nil),
            select: {}, reorder: .init(targeted: { _ in }, drop: { _ in }), close: {}), waitingFor: nil)
        let defaults = UserDefaults(suiteName: "point-toolbar-\(UUID())")!
        let main = try await count(RootView().defaultAppStorage(defaults), waitingFor: "Edit Bot")
        XCTAssertEqual(floating, 1)
        XCTAssertEqual(separate, 0)
        XCTAssertEqual(column, 0)
        XCTAssertEqual(main, 0)
    }

    func testOpenWindowsAndMovedFramesSurviveWithoutTerminationCallback() throws {
        let file = sessionURL(), first = UUID(), second = UUID(), mainOnly = UUID()
        let registry = ConversationWindowRegistry(fileURL: file)
        let firstWindow = mount(first, in: registry)
        let secondWindow = mount(second, in: registry)
        let mainWindow = mount(mainOnly, in: registry, isMain: true)
        defer { firstWindow.close(); secondWindow.close(); mainWindow.close() }
        firstWindow.setFrame(.init(x: 100, y: 100, width: 660, height: 560), display: false)

        // Read from disk while the original process is still alive: no Quit flush.
        let relaunched = ConversationWindowRegistry(fileURL: file)
        relaunched.retainConversations([first, second, mainOnly])
        let selectedMain = mount(first, in: relaunched, isMain: true)
        defer { selectedMain.close() }
        var opened: [UUID] = []
        relaunched.restoreWindows { opened.append($0) }
        XCTAssertEqual(Set(opened), [first, second], "Main selection must neither add nor suppress a pop-out")
        relaunched.restoreWindows { opened.append($0) }
        XCTAssertEqual(opened.count, 2, "Reopening the main window must not repeat restoration")

        let restored = mount(first, in: relaunched)
        defer { restored.close() }
        XCTAssertEqual(restored.frame, firstWindow.frame)
    }

    func testExplicitClosePersistsAndLateCallbacksCannotReopenIt() throws {
        let file = sessionURL(), closedID = UUID(), openID = UUID()
        let registry = ConversationWindowRegistry(fileURL: file)
        let closed = mount(closedID, in: registry), open = mount(openID, in: registry)
        defer { open.close() }
        let host = try XCTUnwrap(closed.contentView as? ConversationWindowHost.Probe)
        closed.close()
        host.updateWindow()
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: closed)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: closed)
        XCTAssertFalse(registry.focus(closedID))

        var reopened: [UUID] = []
        ConversationWindowRegistry(fileURL: file).restoreWindows { reopened.append($0) }
        XCTAssertEqual(reopened, [openID])
    }

    func testQuitKeepsPopoutsEvenWhenAppKitClosesTheirWindows() throws {
        let (store, direct, group) = try fixture()
        let first = mount(direct.id, in: store.conversationWindows)
        let second = mount(group.id, in: store.conversationWindows)
        XCTAssertEqual(AppDelegate().applicationShouldTerminate(NSApplication.shared), .terminateNow)
        first.close()
        second.close()

        let relaunched = ConversationWindowRegistry(fileURL: store.repository.rootURL.appendingPathComponent("conversation-windows.json"))
        var opened: [UUID] = []
        relaunched.restoreWindows { opened.append($0) }
        XCTAssertEqual(Set(opened), [direct.id, group.id])
    }

    func testDeletedConversationIsPrunedAndCannotBeSavedByAnOldHost() throws {
        let (store, direct, group) = try fixture()
        let first = mount(direct.id, in: store.conversationWindows)
        let second = mount(group.id, in: store.conversationWindows)
        defer { first.close(); second.close() }
        XCTAssertTrue(store.delete(group))
        (second.contentView as? ConversationWindowHost.Probe)?.updateWindow()
        let file = store.repository.rootURL.appendingPathComponent("conversation-windows.json")
        var reopened: [UUID] = []
        ConversationWindowRegistry(fileURL: file).restoreWindows { reopened.append($0) }
        XCTAssertEqual(reopened, [direct.id])
    }

    func testRestorationPrunesMissingConversationsAndToleratesCorruptState() throws {
        let file = sessionURL(), valid = UUID(), deleted = UUID()
        let session = ConversationWindowSession(fileURL: file)
        session.save(frame: "", for: valid)
        session.save(frame: "", for: deleted)
        let relaunched = ConversationWindowRegistry(fileURL: file)
        relaunched.retainConversations([valid])
        var opened: [UUID] = []
        relaunched.restoreWindows { opened.append($0) }
        XCTAssertEqual(opened, [valid])
        XCTAssertEqual(Set(ConversationWindowSession(fileURL: file).frames.keys), [valid])

        try Data("partial data".utf8).write(to: file)
        let recovered = ConversationWindowRegistry(fileURL: file)
        recovered.restoreWindows { _ in XCTFail("Corrupt state must not open a window") }
        let window = mount(valid, in: recovered)
        defer { window.close() }
        XCTAssertEqual(Set(ConversationWindowSession(fileURL: file).frames.keys), [valid])
    }
}

@MainActor final class ConversationReadIntegrationTests: HiddenViewTests {
    func testActiveChatClearsUnreadRepliesAndFollowsConversationChangesWithoutAWindowProbe() async throws {
        let f = try fixture()
        let preview = AttachmentPreviewController()
        func chat(_ conversation: BotConversation, state: ControlActiveState) -> some View {
            ChatView(conversation: conversation, attachmentPreview: preview)
                .environment(f.store).environment(\.controlActiveState, state)
        }
        for conversation in [f.directA, f.directB] {
            try f.repository.append(ChatMessage(conversationID: conversation.id, author: .agent(f.a.id),
                body: "Unread reply", delivery: .delivered))
        }
        f.store.refreshTranscripts()
        let root = host(chat(f.directA, state: .inactive))
        try await wait { self.elements(root).contains { $0 is ComposerTextView } }
        XCTAssertEqual(f.store.unreadConversationIDs, [f.directA.id, f.directB.id], "Inactive chats remain unread")

        root.rootView = chat(f.directA, state: .key)
        try await wait { !f.store.hasUnreadMessages(in: f.directA) }
        XCTAssertEqual(f.store.unreadConversationIDs, [f.directB.id])
        try f.repository.append(ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
            body: "Another reply while reading", delivery: .delivered))
        f.store.refreshTranscripts()
        try await wait { !f.store.hasUnreadMessages(in: f.directA) }
        XCTAssertEqual(try f.repository.loadUnreadConversationIDs(), [f.directB.id])

        root.rootView = chat(f.directB, state: .key)
        try await wait { f.store.unreadConversationIDs.isEmpty }
        XCTAssertTrue(try f.repository.loadUnreadConversationIDs().isEmpty)
    }

    func testScrollingTheTranscriptClearsUnreadWithoutAWindowProbe() async throws {
        let f = try fixture()
        for index in 0..<40 {
            try f.repository.append(ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
                body: "Reply \(index)", delivery: .delivered))
        }
        f.store.refreshTranscripts()
        let root = host(ChatView(conversation: f.directA, attachmentPreview: AttachmentPreviewController())
            .environment(f.store).environment(\.controlActiveState, .inactive))
        // Render the viewport before delivering native scroll phases, as in
        // the transcript fixtures. Keep it offscreen, inactive, and probe-free.
        try XCTUnwrap(root.window).orderFront(nil)
        try await wait { self.elements(root).contains { $0 is ComposerTextView } }
        let scroll = try XCTUnwrap(elements(root).compactMap { $0 as? NSScrollView }
            .first { !($0 is ComposerScrollView) })
        try await wait {
            root.layoutSubtreeIfNeeded()
            return (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height
        }
        XCTAssertTrue(f.store.hasUnreadMessages(in: f.directA), "Restoring the scroll position must not mark it read")
        func wheel(delta: Int32, phase: Int64) throws {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        }
        try wheel(delta: 0, phase: 1)
        try await Task.sleep(for: .milliseconds(20))
        try wheel(delta: 100, phase: 2)
        try await Task.sleep(for: .milliseconds(20))
        try wheel(delta: 0, phase: 4)
        try await wait { !f.store.hasUnreadMessages(in: f.directA) }
        XCTAssertTrue(try f.repository.loadUnreadConversationIDs().isEmpty)
    }

    func testNotificationClickScrollsAnOpenTranscriptToItsMessage() async throws {
        let f = try fixture()
        var replies: [ChatMessage] = []
        for index in 0..<40 {
            let reply = ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
                body: "Reply \(index)", delivery: .delivered)
            try f.repository.append(reply)
            replies.append(reply)
        }
        f.store.refreshTranscripts()
        let root = host(ChatView(conversation: f.directA, attachmentPreview: AttachmentPreviewController())
            .environment(f.store).environment(\.controlActiveState, .inactive))
        try XCTUnwrap(root.window).orderFront(nil)
        try await wait { self.elements(root).contains { $0 is ComposerTextView } }
        let scroll = try XCTUnwrap(elements(root).compactMap { $0 as? NSScrollView }
            .first { !($0 is ComposerScrollView) })
        func offset() -> CGFloat { root.layoutSubtreeIfNeeded(); return scroll.contentView.bounds.minY }
        // A new reply arrived while the reader was at the bottom.
        try await wait { (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height * 2 && offset() > 500 }
        f.store.openNotification(conversationID: f.directA.id, messageID: replies[1].id)
        try await wait { offset() < 300 }
    }

    func testTheSidebarOpensAtItsIntendedWidth() async throws {
        let f = try fixture()
        f.store.selectedConversationID = f.directA.id
        let root = host(RootView().environment(f.store))
        let window = try XCTUnwrap(root.window)
        window.setContentSize(NSSize(width: 1160, height: 810))
        window.orderFront(nil)
        try await wait { self.elements(root).contains { $0 is ComposerTextView } }
        var sidebar: NSSplitViewItem?
        try await wait {
            root.layoutSubtreeIfNeeded()
            sidebar = self.splitController(in: root)?.splitViewItems.first
            return sidebar != nil
        }
        let item = try XCTUnwrap(sidebar)
        XCTAssertEqual(item.minimumThickness, 280, "The sidebar's narrowest width is the app's, not the system's")
        XCTAssertEqual(item.maximumThickness, 380)
        XCTAssertEqual(item.viewController.view.frame.width, 326, "The sidebar opens at its ideal width")
    }

    private func splitController(in view: NSView?) -> NSSplitViewController? {
        guard let view else { return nil }
        if let controller = view.nextResponder as? NSSplitViewController { return controller }
        return view.subviews.lazy.compactMap { self.splitController(in: $0) }.first
    }

    func testCreatedChatsFocusTheMessageFieldWithAndWithoutASheet() async throws {
        let f = try fixture()
        f.store.selectedConversationID = f.directA.id
        let root = host(RootView().environment(f.store))
        let window = try XCTUnwrap(root.window)
        window.setContentSize(NSSize(width: 1160, height: 810))
        window.orderFront(nil)
        try await wait { self.elements(root).contains { $0 is ComposerTextView } }

        window.makeFirstResponder(nil)
        f.store.creationSheet = .group
        try await wait { window.attachedSheet != nil }
        let group = try f.group()
        try await wait { window.attachedSheet == nil && window.firstResponder is ComposerTextView }
        XCTAssertEqual(f.store.selectedConversationID, group.id)
        XCTAssertNil(f.store.createdConversationToFocus)

        window.makeFirstResponder(nil)
        XCTAssertTrue(f.store.createAgent(named: "New bot", harnessIdentifier: HarnessProvider.codex.rawValue,
            modelIdentifier: "fixture-model", reasoningEffort: "high", avatarSymbolName: "sparkles",
            avatarColorIndex: 2, avatarImageData: nil, publicDescription: "Research assistant",
            backstory: "Remember the project.", introduces: false))
        try await wait { window.firstResponder is ComposerTextView && f.store.createdConversationToFocus == nil }
        XCTAssertEqual(f.store.selectedConversation?.kind, .direct)
        XCTAssertNotEqual(f.store.selectedConversationID, f.directA.id)
    }

    func testMainWindowMountsReadTrackingAndClearsUnreadOnInput() async throws {
        let f = try fixture()
        f.store.selectedConversationID = f.directA.id
        let root = host(RootView().environment(f.store))
        try await wait { self.elements(root).contains { $0 is ComposerTextView } }
        let probes = elements(root).compactMap { $0 as? ConversationWindowHost.Probe }
        XCTAssertEqual(probes.count, 1, "The actual split-view window must mount its read-state observer")
        let probe = try XCTUnwrap(probes.first)
        XCTAssertEqual(probe.conversationID, f.directA.id)
        XCTAssertTrue(probe.window === root.window)
        for conversation in [f.directA, f.directB] {
            try f.repository.append(ChatMessage(conversationID: conversation.id, author: .agent(f.a.id),
                body: "Incoming reply", delivery: .delivered))
        }
        f.store.refreshTranscripts()
        XCTAssertEqual(f.store.unreadConversationIDs, [f.directA.id, f.directB.id])
        let window = try XCTUnwrap(root.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a",
            charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        NSApplication.shared.sendEvent(event)
        XCTAssertEqual(f.store.unreadConversationIDs, [f.directB.id])
        XCTAssertEqual(try f.repository.loadUnreadConversationIDs(), [f.directB.id])
    }
}

private final class ConversationInteractionEvent: NSEvent {
    private let interactionType: NSEvent.EventType
    private let interactionWindow: NSWindow
    override var type: NSEvent.EventType { interactionType }
    override var window: NSWindow? { interactionWindow }
    init(type: NSEvent.EventType, window: NSWindow) {
        interactionType = type
        interactionWindow = window
        super.init()
    }
    required init?(coder: NSCoder) { nil }
}

@MainActor private final class ConversationInputWindow: NSWindow {
    var receivedEvent: NSEvent?
    override func sendEvent(_ event: NSEvent) { receivedEvent = event }

    func press(_ location: NSPoint) throws {
        receivedEvent = nil
        NSApplication.shared.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: location, modifierFlags: [], timestamp: 0, windowNumber: windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    }
}

private struct SwitchingChatFixture: View {
    let store: NoodleStore
    @State private var preview = AttachmentPreviewController()
    var body: some View {
        if let conversation = store.selectedConversation {
            ChatView(conversation: conversation, attachmentPreview: preview)
                .environment(store)
        }
    }
}
