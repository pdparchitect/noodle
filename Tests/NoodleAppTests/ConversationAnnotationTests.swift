// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import SwiftUI
import XCTest
import NoodleCore
@testable import Noodle

final class ConversationAnnotationTests: XCTestCase {
    @MainActor func testClosedWindowIsNotReattachedByARepresentableUpdate() async throws {
        let controller = ConversationAnnotationController()
        let id = UUID()
        func content(_ title: String) -> some View {
            ConversationAnnotationHost(controller: controller, conversationID: id,
                title: title, save: { _, _, _, _ in })
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hostingView = NSHostingView(rootView: content("Before close"))
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(controller.window === window)

        window.close()
        XCTAssertNil(controller.window)
        // Focus changes can ask SwiftUI to update before AppKit has cleared
        // the view's window pointer, including from inside NSWindow.dealloc.
        hostingView.rootView = content("Update during teardown")
        hostingView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(controller.window, "A content update must not reattach a closed window")
        window.contentView = nil
    }

    @MainActor func testReopenedWindowIsReattached() async throws {
        let controller = ConversationAnnotationController()
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close(); window.contentView = nil }
        let hostingView = NSHostingView(rootView: ConversationAnnotationHost(controller: controller,
            conversationID: UUID(), title: "Reopen", save: { _, _, _, _ in }))
        window.contentView = hostingView
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(controller.window === window)

        window.close()
        XCTAssertNil(controller.window)
        // The main window keeps its views while closed and is shown again on reopen.
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(controller.window === window, "Annotations must work again after the window is reopened")
    }

    @MainActor func testPendingAnnotationMountIsCancelledOnDetachAndReplacement() async throws {
        let first = ConversationAnnotationController(), second = ConversationAnnotationController()
        let host = ConversationAnnotationHost.Host(controller: first)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close(); window.contentView = nil }
        window.contentView = host
        host.setController(second)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(first.window)
        XCTAssertTrue(second.window === window)

        host.setController(first)
        window.contentView = nil
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(first.window)
        XCTAssertNil(second.window)
    }

    @MainActor func testAnnotationHostSurvivesRepeatedFocusedWindowTeardown() async throws {
        for _ in 0..<30 {
            let controller = ConversationAnnotationController()
            autoreleasepool {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let hostingView = NSHostingView(rootView:
                    TextField("Draft", text: .constant("Focused editor"))
                        .background(ConversationAnnotationHost(controller: controller, conversationID: UUID(),
                            title: "Teardown", save: { _, _, _, _ in })))
                window.contentView = hostingView
                hostingView.layoutSubtreeIfNeeded()
                window.makeFirstResponder(hostingView)
                window.close()
            }
            try await Task.sleep(for: .milliseconds(10))
            XCTAssertNil(controller.window)
        }
    }

    func testTextSnapshotPersistsMessageReferenceThroughEditingAndDelivery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-note-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Reviewer")
        let message = ChatMessage(conversationID: bot.conversation.id, author: .agent(bot.agent.id),
            body: "A **specific** suggestion", delivery: .delivered)
        try repository.append(message)
        let raw = Data(message.body.utf8)
        let source = ConversationAttachment(conversationID: message.conversationID, originalFilename: "Message.txt",
            storedFilename: "Message.txt", mediaType: "text/plain", byteCount: Int64(raw.count))
        let note = AttachmentAnnotation(source: source, quote: "specific", comment: "Explain this",
            sourceMessageID: message.id)
        let saved = try ConversationAnnotationContent.save(note, content: Data(note.textRepresentation.utf8),
            source: source, sourceData: raw, repository: repository)
        XCTAssertNotEqual(saved.source.id, source.id)
        XCTAssertEqual(saved.attachment.annotation?.sourceAttachmentID, saved.source.id)
        XCTAssertEqual(saved.attachment.annotation?.sourceMessageID, message.id)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(saved.source)), raw)
        let savedNote = try XCTUnwrap(saved.attachment.annotation)
        XCTAssertEqual(try String(contentsOf: repository.attachmentFileURL(saved.attachment), encoding: .utf8), savedNote.textRepresentation)
        XCTAssertTrue(savedNote.textRepresentation.contains(message.id.uuidString))
        XCTAssertEqual(try repository.loadMessages(conversationID: message.conversationID).count, 1, "Save must not send")
        var drafts = ConversationDrafts()
        drafts.restoreAnnotations(try repository.loadAttachments(conversationID: message.conversationID),
            messages: [message], conversationID: message.conversationID)
        XCTAssertEqual(drafts[message.conversationID].attachments.map(\.id), [saved.attachment.id])
        let revised = savedNote.replacingComment("Explain this in detail")
        let edited = try repository.reviseAnnotationComment(saved.attachment, comment: revised.comment,
            content: Data(revised.textRepresentation.utf8))
        _ = try repository.sendUserMessage(conversationID: message.conversationID, body: "Review this", attachmentIDs: [edited.id])
        let delivery = try XCTUnwrap(repository.latestMessages(for: bot.agent.id, consuming: false).last)
        XCTAssertEqual(delivery.attachments.first?.annotation?.sourceMessageID, message.id)
        XCTAssertEqual(delivery.attachments.first?.annotation?.quote, "specific")
        XCTAssertEqual(delivery.attachments.first?.annotation?.comment, revised.comment)
    }

    func testWebLinkAnnotationSavesItsSourceAsALinkAttachment() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-note-link-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Reviewer")
        // Any page the preview opens can be commented on, local servers and mixed-case hosts included.
        for (link, expected, filename) in [("https://example.com/page", "https://example.com/page", "example.com.webloc"),
                                           ("http://192.168.64.182:3401/", "http://192.168.64.182:3401/", "192.168.64.182.webloc"),
                                           ("http://localhost:3000/#top", "http://localhost:3000/#top", "localhost.webloc"),
                                           ("https://Example.COM/Page", "https://example.com/Page", "example.com.webloc")] {
            let page = try XCTUnwrap(URL(string: link)), canonical = try XCTUnwrap(URL(string: expected))
            let (source, raw) = try WebLinkPreview.source(for: page, conversationID: bot.conversation.id)
            XCTAssertEqual(source.url, canonical)
            let note = AttachmentAnnotation(source: source, quote: "Heading", comment: "Look here")
            let saved = try ConversationAnnotationContent.save(note, content: Data(note.textRepresentation.utf8),
                source: source, sourceData: raw, repository: repository)
            XCTAssertEqual(saved.source.url, canonical)
            XCTAssertEqual(saved.source.originalFilename, filename)
            XCTAssertEqual(saved.attachment.annotation?.sourceAttachmentID, saved.source.id)
            XCTAssertEqual(try repository.loadAttachments(conversationID: bot.conversation.id).first { $0.id == saved.source.id }?.url, canonical)
        }
    }

    func testInvalidMessageReferenceRollsBackSourceAndOldMetadataStillDecodes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-note-invalid-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let first = try repository.createAgent(named: "First")
        let second = try repository.createAgent(named: "Second")
        let message = ChatMessage(conversationID: second.conversation.id, author: .user, body: "Elsewhere", delivery: .delivered)
        try repository.append(message)
        let source = ConversationAttachment(conversationID: first.conversation.id, originalFilename: "Message.txt",
            storedFilename: "Message.txt", mediaType: "text/plain", byteCount: 1)
        for id in [message.id, UUID()] {
            let note = AttachmentAnnotation(source: source, quote: "Elsewhere", comment: "Wrong conversation", sourceMessageID: id)
            XCTAssertThrowsError(try ConversationAnnotationContent.save(note, content: Data(), source: source,
                sourceData: Data("Elsewhere".utf8), repository: repository))
            XCTAssertTrue(try repository.loadAttachments(conversationID: first.conversation.id).isEmpty)
        }
        let old = AttachmentAnnotation(source: source, quote: "Old quote", comment: "Old feedback")
        let wire = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: wire, as: UTF8.self).contains("sourceMessageID"))
        XCTAssertEqual(try JSONDecoder().decode(AttachmentAnnotation.self, from: wire), old)
    }
}

/// A test process cannot activate, so no window ever becomes key on its own.
private final class KeyedWindow: NSWindow {
    override var isKeyWindow: Bool { isVisible }
}

@MainActor final class ConversationAnnotationShortcutTests: HiddenViewTests {
    func testShortcutsAndMenuWorkAfterTheMainWindowIsClosedAndReopened() async throws {
        let f = try fixture()
        try f.repository.append(ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
            body: "Annotate me", delivery: .delivered))
        f.store.refreshTranscripts()
        f.store.selectedConversationID = f.directA.id
        let window = KeyedWindow(contentRect: .init(x: -10000, y: -10000, width: 1000, height: 700),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: RootView().environment(f.store))
        window.contentView = root
        defer { window.close(); window.contentView = nil }
        window.orderFront(nil)
        try await wait { self.elements(root).contains { $0 is ComposerTextView } }

        func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
        let controller = try XCTUnwrap(allViews(root)
            .compactMap { ($0 as? ConversationAnnotationHost.Host)?.controller }.first)
        let menu = AnnotationCommandsState.shared
        func assertAvailable(_ moment: String) async throws {
            try await wait { controller.canAnnotate && menu.conversationEnabled && menu.conversationOwner === controller }
            // The real dispatch path: local event monitors run inside sendEvent.
            let regionShortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.command, .shift], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "R", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
            XCTAssertTrue(KeyboardBindings.shared.matches(.annotateRegion, event: regionShortcut))
            NSApp.sendEvent(regionShortcut)
            XCTAssertFalse(controller.canAnnotate, "⇧⌘R must start a region annotation \(moment)")
            XCTAssertFalse(menu.conversationEnabled, "A running annotation disables the menu items")
            // Stop before the window capture, which needs Screen Recording access.
            controller.cancel()
            XCTAssertTrue(controller.canAnnotate)
        }

        try await assertAvailable("on first open")
        window.close()
        try await wait { !menu.conversationEnabled }
        // Reopening Noodle shows the same main window with the views it kept.
        window.orderFront(nil)
        try await assertAvailable("after the window is reopened")
    }

    func testHubLiveViewsCanBeAnnotatedIntoTheirConversation() throws {
        let f = try fixture()
        let panels = HubSurfacePanels()
        try assertAnnotatable(HubSurfaceTarget(conversationID: f.directA.id, attachmentID: UUID(), title: "Board"),
                              in: panels, store: f.store)
        try assertAnnotatable(HubSurfaceTarget(conversationID: f.directA.id, attachmentID: UUID(), title: "Board",
                                               noodlet: true), in: panels, store: f.store)
    }

    /// ⇧⌘A in a table beeped (#185): a mouse-down in a cell found no message, so nothing was quoted.
    func testTableCellsCanBeAnnotatedInTheChatAndInTheWholeTable() async throws {
        let f = try fixture()
        NSApplication.shared.setActivationPolicy(.accessory)
        let rows = (1...10).map { "| Town \($0) | \($0) |" }.joined(separator: "\n")
        let message = ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
            body: "| City | Note |\n|---|---|\n| Paris | **capital** city |\n" + rows, delivery: .delivered)
        let controller = ConversationAnnotationController()
        let view = host(MessageBubble(message: message, hasConversationBackground: false,
            selectedAttachmentID: .constant(nil), previewAttachment: { _, _ in }, showAgentProfile: nil)
            .padding().environment(f.store).environment(\.conversationAnnotations, controller))
        let window = try XCTUnwrap(view.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        controller.attach(to: window)

        func pressMouse(on node: NSObject, in window: NSWindow, controller: ConversationAnnotationController) throws {
            let frame = try XCTUnwrap((node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue)
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            XCTAssertTrue(controller.handle(event) === event, "A mouse-down still selects text")
        }
        try pressMouse(on: try await control("capital city", in: view), in: window, controller: controller)
        XCTAssertEqual(controller.selectedText?.message?.id, message.id, "A table cell's text must belong to its message")
        // What a cell copies is accepted as a quote from its message.
        XCTAssertTrue(String(MessageMarkdownCache.shared.render(message).characters).contains("capital city"))

        // The whole table, opened from its folded rows, can be annotated too.
        press(try await control("5 more rows", in: view))
        var reader: NSView?
        try await wait {
            reader = NSApp.windows.filter { $0.isVisible && $0 !== window }
                .compactMap(\.contentView).first { self.elements($0).contains { self.labels($0).contains("Town 10") } }
            return reader != nil
        }
        let content = try XCTUnwrap(reader), readerWindow = try XCTUnwrap(content.window)
        defer { readerWindow.close() }
        func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
        var readerController: ConversationAnnotationController?
        try await wait {
            readerController = allViews(content).compactMap { ($0 as? ConversationAnnotationText.Marker)?.controller }
                .first { $0.window === readerWindow }
            return readerController != nil
        }
        let annotations = try XCTUnwrap(readerController)
        try pressMouse(on: try await control("Town 10", in: content), in: readerWindow, controller: annotations)
        XCTAssertEqual(annotations.selectedText?.message?.id, message.id)
        XCTAssertEqual(annotations.conversationID, message.conversationID)
    }

    /// The table grid itself carries its message, so Pion's and Rook's tables, drawn with the same grid in their own
    /// frame, can be annotated with ⇧⌘A as Noodle's are.
    func testTheTableGridOnItsOwnBelongsToItsMessage() async throws {
        let f = try fixture()
        NSApplication.shared.setActivationPolicy(.accessory)
        let message = ChatMessage(conversationID: f.directA.id, author: .agent(f.a.id),
            body: "| City | Note |\n|---|---|\n| Paris | **capital** city |", delivery: .delivered)
        guard case .table(let table) = try XCTUnwrap(MessageSegment.split(message.body).first) else { return XCTFail("no table") }
        let controller = ConversationAnnotationController()
        let view = host(MessageTableGrid(table: table, message: message, sort: .constant(nil))
            .padding().environment(\.conversationAnnotations, controller))
        let window = try XCTUnwrap(view.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        controller.attach(to: window)

        let cell = try await control("capital city", in: view)
        let frame = try XCTUnwrap((cell.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertTrue(controller.handle(event) === event)
        XCTAssertEqual(controller.selectedText?.message?.id, message.id)
    }

    private func assertAnnotatable(_ target: HubSurfaceTarget, in panels: HubSurfacePanels, store: NoodleStore) throws {
        func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
        panels.open(target, store: store)
        let panel = try XCTUnwrap(panels.panel(for: target))
        let controller = try XCTUnwrap(panels.annotations(for: target))
        XCTAssertTrue(controller.window === panel)
        XCTAssertEqual(controller.conversationID, target.conversationID)
        let views = allViews(try XCTUnwrap(panel.contentView))
        XCTAssertFalse(views.compactMap { $0 as? NSButton }.contains { $0.title.hasPrefix("Annotate") },
                       "Annotating is by shortcut, not a header button")
        // The header lies in the transparent title bar, whose safe area would push the switch down.
        let switches = views.compactMap { $0 as? NSHostingView<HubNoodletSwitch> }
        for header in switches {
            XCTAssertEqual(header.safeAreaRegions, [], "The Run on Hub switch sits on the header line")
        }
        XCTAssertEqual(!switches.isEmpty, target.noodlet)
        panel.close()
        XCTAssertNil(panels.annotations(for: target), "Closing the panel ends its annotations")
    }
}
