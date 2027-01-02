// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
import NoodleCore
@testable import Noodle
@testable import NoodleRuntime

@MainActor final class TranscriptLayoutTests: XCTestCase {
    // A main-queue timeout cannot detect a main-thread SwiftUI layout loop.
    private func watchdog() -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 30)
        timer.setEventHandler {
            FileHandle.standardError.write(Data("FAIL: transcript layout test exceeded 30 seconds (possible main-thread layout hang)\n".utf8))
            _exit(1)
        }
        timer.resume()
        return timer
    }

    private func imageFile(width: Int, height: Int) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-layout-\(UUID()).png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor.systemOrange.setFill()
        NSRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    private func attachment(file: URL, annotated: Bool) -> ConversationAttachment {
        let source = ConversationAttachment(conversationID: UUID(), originalFilename: "Screenshot.png",
            storedFilename: file.lastPathComponent, mediaType: "image/png", byteCount: 1)
        guard annotated else { return source }
        return ConversationAttachment(conversationID: source.conversationID, originalFilename: "Annotation.png",
            storedFilename: file.lastPathComponent, mediaType: "image/png", byteCount: 1,
            annotation: AttachmentAnnotation(source: source, comment: "Look at this region",
                region: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.5)))
    }

    private func window<Content: View>(_ content: Content, width: CGFloat = 760) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 40, y: 40, width: width, height: 620),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content)
        window.orderFront(nil)
        return window
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(250)) }

    /// Waits until a condition holds, for as long as a busy machine may need; the caller then asserts it.
    private func waitUntil(within limit: Duration = .seconds(10), _ condition: () throws -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < end, try !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func waitForThumbnail(_ file: URL) async throws {
        // Generous for a busy machine; it returns as soon as the thumbnail is cached.
        let end = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < end {
            if AttachmentThumbnailCache.shared.object(forKey: file as NSURL) != nil {
                try await settle()
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The real thumbnail loader did not complete")
    }

    func testLoadingImageAndRegionAnnotationThumbnailsPreservesRowHeight() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        for annotated in [false, true] {
            for (width, height) in [(800, 400), (400, 800)] {
                let file = try imageFile(width: width, height: height)
                let model = ThumbnailLayoutModel()
                let window = window(ThumbnailLayoutFixture(model: model,
                    attachment: attachment(file: file, annotated: annotated), file: file))
                defer { window.close(); window.contentView = nil }
                try await settle()
                let initialHeight = model.height
                XCTAssertGreaterThan(initialHeight, 0)
                XCTAssertNil(AttachmentThumbnailCache.shared.object(forKey: file as NSURL))
                model.shouldLoad = true
                try await waitForThumbnail(file)
                XCTAssertEqual(model.height, initialHeight, accuracy: 1,
                    "Loading a \(width)x\(height) \(annotated ? "region annotation" : "image") must not resize its transcript row")
                model.shouldLoad = false
                try await settle()
                model.shouldLoad = true
                try await settle()
                XCTAssertEqual(model.height, initialHeight, accuracy: 1, "Revisiting a cached thumbnail must keep the same height")
            }
        }
    }

    /// A transcript keeps the rows it built, so a row scrolled away must not keep its picture too.
    func testARowScrolledAwayLetsGoOfItsPicture() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let file = try imageFile(width: 800, height: 400)
        let model = ThumbnailLayoutModel()
        let window = window(ThumbnailLayoutFixture(model: model, attachment: attachment(file: file, annotated: false), file: file))
        defer { window.close(); window.contentView = nil }
        model.shouldLoad = true
        try await waitForThumbnail(file)
        weak var shown = AttachmentThumbnailCache.shared.object(forKey: file as NSURL)
        XCTAssertNotNil(shown)
        AttachmentThumbnailCache.shared.removeObject(forKey: file as NSURL)
        model.shouldLoad = false
        let end = ContinuousClock.now.advanced(by: .seconds(15))
        while shown != nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(shown)
    }

    func testTextAndLegacyAnnotationsDoNotReserveAnImageTheyCannotLoad() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("missing-annotation-\(UUID()).pdf")
        let source = attachment(file: file, annotated: false)
        for note in [AttachmentAnnotation(source: source, quote: "Selected text", comment: "A text note"),
                     AttachmentAnnotation(source: source, comment: "An older note",
                         region: .init(x: 0, y: 0, width: 1, height: 1), version: 1)] {
            let annotation = ConversationAttachment(conversationID: source.conversationID,
                originalFilename: "Annotation", storedFilename: file.lastPathComponent,
                mediaType: note.mediaType, byteCount: 1, annotation: note)
            let model = ThumbnailLayoutModel()
            let window = window(ThumbnailLayoutFixture(model: model, attachment: annotation, file: file))
            defer { window.close(); window.contentView = nil }
            try await settle()
            let initialHeight = model.height
            XCTAssertGreaterThan(initialHeight, 0)
            XCTAssertLessThan(initialHeight, 190, "Text-only and legacy notes should remain compact")
            model.shouldLoad = true
            try await settle()
            XCTAssertEqual(model.height, initialHeight, accuracy: 1)
            XCTAssertNil(AttachmentThumbnailCache.shared.object(forKey: file as NSURL))
        }
    }

    func testThumbnailLoadingDuringScrollAndIncomingMessagesKeepsTranscriptResponsive() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let file = try imageFile(width: 800, height: 500)
        let model = TranscriptLayoutModel(rows: (0..<120).map { _ in attachment(file: file, annotated: true) }, file: file)
        let window = window(TranscriptLayoutFixture(model: model))
        defer { window.close(); window.contentView = nil }
        try await settle()
        let scroll = try XCTUnwrap(findScroll(window.contentView!))
        XCTAssertTrue(atBottom(scroll))
        // Load thumbnails during an active gesture; app rows begin loading only
        // after visibility changes, unlike the old fixed-rectangle fixture.
        wheel(scroll, delta: 0, phase: 1)
        wheel(scroll, delta: 240, phase: 2)
        model.shouldLoad = true
        try await waitForThumbnail(file)
        for step in 0..<20 {
            wheel(scroll, delta: step < 10 ? 180 : -180, phase: 2)
            if step.isMultiple(of: 4) {
                model.rows.append(attachment(file: file, annotated: true))
                model.overlayHeight = step.isMultiple(of: 8) ? 130 : 70
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        wheel(scroll, delta: 0, phase: 4)
        try await settle()
        XCTAssertFalse(model.visible.isEmpty)
        // History remains navigable after loading, reflow, and appends.
        wheel(scroll, delta: 0, phase: 1)
        for _ in 0..<10 {
            wheel(scroll, delta: 500, phase: 2)
            try await Task.sleep(for: .milliseconds(30))
        }
        wheel(scroll, delta: 0, phase: 4)
        try await settle()
        XCTAssertFalse(atBottom(scroll))
        XCTAssertFalse(model.saved.isAtBottom)
        let readingID = try XCTUnwrap(model.saved.messageID)
        model.rows.append(attachment(file: file, annotated: true))
        try await settle()
        XCTAssertTrue(model.visible.contains(readingID), "An incoming reply must leave the reading message visible")
        for width: CGFloat in [440, 820, 550, 760] {
            window.setContentSize(.init(width: width, height: 620))
            try await settle()
            XCTAssertTrue(model.visible.contains(readingID), "Resizing must preserve the reading message")
        }
        wheel(scroll, delta: 0, phase: 1)
        for _ in 0..<20 {
            wheel(scroll, delta: -800, phase: 2)
            try await Task.sleep(for: .milliseconds(30))
        }
        wheel(scroll, delta: 0, phase: 4)
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertTrue(atBottom(scroll))
        XCTAssertTrue(model.saved.isAtBottom)
        model.rows.append(attachment(file: file, annotated: true))
        try await settle()
        XCTAssertTrue(atBottom(scroll), "Following latest must still work after the gesture ends")
    }

    func testFullChatWithMixedRowsSurvivesScrollingResizingAndConversationSwitches() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-chat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Layout Bot")
        let other = try repository.createGroup(named: "Other Chat", participantIDs: [bot.agent.id], existingAgents: [bot.agent])
        let file = try imageFile(width: 640, height: 480)
        let data = try Data(contentsOf: file)
        let source = try repository.importAttachment(from: file, into: bot.conversation.id, mediaType: "image/png")
        for index in 0..<160 {
            var attachments: [UUID] = []
            if index.isMultiple(of: 4) || index == 159 {
                let note = AttachmentAnnotation(source: source, comment: "Check region \(index)",
                    region: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
                let saved = try repository.importAttachment(data: data, originalFilename: "Region \(index).png",
                    into: bot.conversation.id, mediaType: "image/png", annotation: note)
                attachments = [saved.id]
            } else if index.isMultiple(of: 7) { attachments = [source.id] }
            try repository.append(ChatMessage(conversationID: bot.conversation.id,
                author: index.isMultiple(of: 3) ? .user : .agent(bot.agent.id),
                body: String(repeating: "Paragraph **\(index)** with selectable text and `inline code`.\n", count: index % 13 + 1),
                delivery: .delivered, attachmentIDs: attachments))
        }
        let suite = "transcript-chat-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(homeDirectory: root,
            applicationsDirectory: root, executableSearchDirectories: [], applicationBundleURL: root), defaults: defaults)
        let store = NoodleStore(repository: repository, runtime: runtime, connectsServices: false)
        defer { store.stopMonitoring() }
        XCTAssertTrue(store.storageReady, store.errorMessage ?? "Storage failed")
        store.selectedConversationID = bot.conversation.id
        let window = window(FullTranscriptLayoutFixture(store: store))
        defer { window.close(); window.contentView = nil }
        try await settle()
        for round in 0..<4 {
            let scroll = try XCTUnwrap(findScroll(window.contentView!))
            wheel(scroll, delta: 0, phase: 1)
            for step in 0..<10 {
                wheel(scroll, delta: step < 6 ? 450 : -150, phase: 2)
                window.setContentSize(.init(width: CGFloat([440, 820, 550, 760][step % 4]), height: 620))
                if step.isMultiple(of: 3) {
                    try repository.append(ChatMessage(conversationID: bot.conversation.id, author: .agent(bot.agent.id),
                        body: "Incoming reply \(round)-\(step)", delivery: .delivered))
                    store.refreshTranscripts()
                    store.setDraft(String(repeating: "Draft line\n", count: step + 1), for: bot.conversation.id)
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            wheel(scroll, delta: 0, phase: 4)
            try await settle()
            XCTAssertTrue(scroll.documentView!.frame.height.isFinite)
            XCTAssertGreaterThan(scroll.documentView!.frame.height, scroll.contentView.bounds.height)
            store.selectedConversationID = other.id
            try await Task.sleep(for: .milliseconds(40))
            store.selectedConversationID = bot.conversation.id
            try await settle()
        }
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.messages(for: bot.conversation).count, 176)
        XCTAssertTrue(store.draft(for: other.id).isEmpty)
        XCTAssertFalse(store.draft(for: bot.conversation.id).isEmpty)
    }

    /// A mounted chat of linked messages; `body` runs once the first layout has settled.
    private func withLinkedChat(messages count: Int = 12, beforeOpening prepare: (NoodleStore, BotConversation) -> Void = { _, _ in },
                                _ body: (NoodleStore, WorkspaceRepository, (agent: AgentRecord, conversation: BotConversation), NSWindow) async throws -> Void) async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-typing-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Typing Bot")
        for index in 0..<count {
            try repository.append(ChatMessage(conversationID: bot.conversation.id,
                author: index.isMultiple(of: 2) ? .user : .agent(bot.agent.id),
                body: "Message **\(index)** with a link https://example.com/\(UUID())", delivery: .delivered))
        }
        let suite = "transcript-typing-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(homeDirectory: root,
            applicationsDirectory: root, executableSearchDirectories: [], applicationBundleURL: root), defaults: defaults)
        let store = NoodleStore(repository: repository, runtime: runtime, connectsServices: false)
        defer { store.stopMonitoring() }
        XCTAssertTrue(store.storageReady, store.errorMessage ?? "Storage failed")
        store.selectedConversationID = bot.conversation.id
        prepare(store, bot.conversation)
        let window = window(FullTranscriptLayoutFixture(store: store))
        defer { window.close(); window.contentView = nil }
        try await settle()
        try await body(store, repository, (bot.agent, bot.conversation), window)
    }

    /// Where the transcript's first row sits in the conversation, or nil when it holds none.
    private func firstRowIndex(_ store: NoodleStore, _ conversation: BotConversation) -> Int? {
        store.messages(for: conversation).firstIndex { $0.id == TranscriptRenderProbe.firstTranscriptRow }
    }

    func testALongConversationHoldsOnlyItsNewestMessagesAsItGrows() async throws {
        try await withLinkedChat(messages: 400) { store, repository, bot, _ in
            XCTAssertLessThanOrEqual(TranscriptRenderProbe.transcriptRows, 100,
                "Opening a 400-message conversation handed the transcript \(TranscriptRenderProbe.transcriptRows) messages")
            try repository.append(ChatMessage(conversationID: bot.conversation.id, author: .agent(bot.agent.id),
                body: "A new reply", delivery: .delivered))
            store.refreshTranscripts()
            try await settle()
            XCTAssertLessThanOrEqual(TranscriptRenderProbe.transcriptRows, 101,
                "A new reply handed the transcript \(TranscriptRenderProbe.transcriptRows) messages")
        }
    }

    func testScrollingToTheTopReachesTheFirstMessage() async throws {
        try await withLinkedChat(messages: 400) { store, _, bot, window in
            let scroll = try XCTUnwrap(findScroll(window.contentView!))
            for _ in 0..<20 where firstRowIndex(store, bot.conversation) != 0 {
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                try await settle()
            }
            XCTAssertEqual(firstRowIndex(store, bot.conversation), 0, "Scrolling up never reached the first message")
        }
    }

    func testAReadingPositionBeforeTheNewestMessagesOpensThere() async throws {
        try await withLinkedChat(messages: 400, beforeOpening: { store, conversation in
            let reading = store.messages(for: conversation)[20].id
            store.saveTranscriptViewport(TranscriptViewport(offset: 1, isAtBottom: false, messageID: reading), for: conversation.id)
        }) { store, _, bot, window in
            // Opening pages the older rows in and scrolls to the reading position on a later turn of the main thread, as a
            // reveal does, so the first settle can find the rows in place but the scroll still to come. Wait for the
            // scroll itself, then make sure it stays.
            try await waitUntil {
                let scroll = try XCTUnwrap(findScroll(window.contentView!))
                return (firstRowIndex(store, bot.conversation) ?? .max) <= 20 && !atBottom(scroll)
            }
            try await settle()
            let first = try XCTUnwrap(firstRowIndex(store, bot.conversation))
            XCTAssertLessThanOrEqual(first, 20, "The transcript starts at message \(first), after the one being read")
            XCTAssertFalse(atBottom(try XCTUnwrap(findScroll(window.contentView!))), "It opened at the end, not where the reading was")
        }
    }

    func testRevealingAMessageBeforeTheNewestMessagesShowsIt() async throws {
        try await withLinkedChat(messages: 400) { store, _, bot, window in
            let target = store.messages(for: bot.conversation)[30].id
            // As opening its notification does.
            store.saveTranscriptViewport(TranscriptViewport(isAtBottom: false, messageID: target), for: bot.conversation.id)
            NotificationCenter.default.post(name: .revealTranscriptMessage, object: target)
            // The reveal pages the older rows in and scrolls to the message on a later turn of the main thread. On a busy
            // machine paging them in can outlast a settle, which then finds the rows in place but the scroll still to
            // come, so wait for the scroll itself, then make sure it stays.
            try await waitUntil {
                let scroll = try XCTUnwrap(findScroll(window.contentView!))
                return (firstRowIndex(store, bot.conversation) ?? .max) <= 30 && !atBottom(scroll)
            }
            try await settle()
            let first = try XCTUnwrap(firstRowIndex(store, bot.conversation))
            XCTAssertLessThanOrEqual(first, 30, "The transcript starts at message \(first), after the revealed one")
            XCTAssertFalse(atBottom(try XCTUnwrap(findScroll(window.contentView!))), "It stayed at the end instead of showing the message")
        }
    }

    func testOpeningALongConversationBuildsOnlyTheRowsNearTheViewport() async throws {
        let rendered = TranscriptRenderProbe.bubbleBodies
        try await withLinkedChat(messages: 400) { _, _, _, _ in
            let built = TranscriptRenderProbe.bubbleBodies - rendered
            XCTAssertGreaterThan(built, 0, "The transcript must have rendered its rows")
            XCTAssertLessThan(built, 120, "Opening a 400-message conversation built \(built) rows")
        }
    }

    func testReevaluatedTranscriptRowsDoNotDetectTheirLinksAgain() async throws {
        try await withLinkedChat { store, repository, bot, _ in
            let scanned = TranscriptRenderProbe.linkScans, rendered = TranscriptRenderProbe.bubbleBodies
            XCTAssertGreaterThan(scanned, 0, "The rows must have looked for a link to preview")
            try repository.append(ChatMessage(conversationID: bot.conversation.id, author: .agent(bot.agent.id),
                body: "A reply without a link", delivery: .delivered))
            store.refreshTranscripts()
            try await settle()
            XCTAssertGreaterThan(TranscriptRenderProbe.bubbleBodies, rendered + 1, "The new message must re-evaluate rows")
            XCTAssertLessThanOrEqual(TranscriptRenderProbe.linkScans - scanned, 2,
                "Only the new message may be scanned for links")
        }
    }

    func testTypingInTheComposerDoesNotReevaluateTranscriptRows() async throws {
        try await withLinkedChat { store, _, bot, window in
        func editor(in view: NSView?) -> ComposerTextView? {
            if let editor = view as? ComposerTextView { return editor }
            return view?.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        let composer = try XCTUnwrap(editor(in: window.contentView))
        // The first character swaps the send control; later ones change only the draft.
        composer.insertText("H", replacementRange: composer.selectedRange())
        try await settle()
        let rendered = TranscriptRenderProbe.bubbleBodies
        XCTAssertGreaterThan(rendered, 0, "The transcript must have rendered its rows")
        for character in "ello there" {
            composer.insertText(String(character), replacementRange: composer.selectedRange())
            try await Task.sleep(for: .milliseconds(20))
        }
        try await settle()
        XCTAssertEqual(store.draft(for: bot.conversation.id), "Hello there")
        XCTAssertEqual(TranscriptRenderProbe.bubbleBodies, rendered,
            "Typing re-evaluated \(TranscriptRenderProbe.bubbleBodies - rendered) transcript rows")
        }
    }

    func testAddingAReactionDoesNotResizeItsTranscriptRow() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-reaction-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Reaction Bot")
        let file = try imageFile(width: 640, height: 480)
        let saved = try repository.importAttachment(from: file, into: bot.conversation.id, mediaType: "image/png")
        try repository.append(ChatMessage(conversationID: bot.conversation.id, author: .user,
            body: "A message someone is about to react to", delivery: .delivered))
        try repository.append(ChatMessage(conversationID: bot.conversation.id, author: .agent(bot.agent.id),
            body: "A reply with a screenshot", delivery: .delivered, attachmentIDs: [saved.id]))
        let suite = "transcript-reaction-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(homeDirectory: root,
            applicationsDirectory: root, executableSearchDirectories: [], applicationBundleURL: root), defaults: defaults)
        let store = NoodleStore(repository: repository, runtime: runtime, connectsServices: false)
        defer { store.stopMonitoring() }
        XCTAssertTrue(store.storageReady, store.errorMessage ?? "Storage failed")
        for message in store.messages(for: bot.conversation) {
            let model = ReactionLayoutModel()
            let window = window(ReactionLayoutFixture(store: store, conversation: bot.conversation,
                messageID: message.id, model: model))
            defer { window.close(); window.contentView = nil }
            try await settle()
            let plainHeight = model.height
            XCTAssertGreaterThan(plainHeight, 0)
            let kind = (message.attachmentIDs ?? []).isEmpty ? "text" : "attachment"
            store.toggleReaction("\u{2764}\u{FE0F}", on: message)
            try await settle()
            XCTAssertTrue(store.messages(for: bot.conversation).contains { $0.id == message.id && !($0.reactions ?? []).isEmpty },
                "The reaction must have been saved")
            XCTAssertEqual(model.height, plainHeight, accuracy: 0.5,
                "Reacting to a \(kind) message resized its row by \(model.height - plainHeight)pt")
            store.removeReaction("\u{2764}\u{FE0F}", on: message)
            try await settle()
            XCTAssertEqual(model.height, plainHeight, accuracy: 0.5,
                "Removing the reaction from a \(kind) message resized its row")
        }
    }

    // MARK: Opening a conversation shows its newest messages

    /// A picture for a link card, as a page's preview image.
    private func picture(width: Int, height: Int) throws -> NSImage {
        try XCTUnwrap(NSImage(contentsOf: try imageFile(width: width, height: height)))
    }

    /// A message body of the kinds a busy group holds: long folded replies with code, tables, links with
    /// pictured cards and short answers. Every link's card is remembered, so nothing is fetched.
    private func busyBody(_ index: Int, card: NSImage) -> String {
        switch index % 6 {
        case 0:
            return "Reply **\(index)**:\n\n" + String(repeating: "A long paragraph about the change, with `code` and detail.\n\n", count: 12)
                + "```swift\nlet value = \(index)\nprint(value)\n```"
        case 1:
            return "| File | Lines |\n| --- | --- |\n| ChatView.swift | \(index) |\n| TranscriptScrollView.swift | \(index * 2) |"
        case 2, 4:
            let url = URL(string: "https://github.com/pdparchitect/noodle/pull/\(index)")!
            LinkPreviewMetadataCache.shared.remember(url, title: "Pull request \(index)", image: card)
            return "Opened \(url.absoluteString)"
        default:
            return "Short answer \(index)."
        }
    }

    private struct BusyChat {
        let store: NoodleStore
        let repository: WorkspaceRepository
        let bot: AgentRecord
        let direct: BotConversation
        let group: BotConversation
    }

    /// A store with a short direct conversation and a busy group of `count` messages ending in a link card.
    private func withBusyGroup(messages count: Int, _ body: (BusyChat) async throws -> Void) async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-busy-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let bot = try repository.createAgent(named: "Busy Bot")
        let group = try repository.createGroup(named: "Busy Group", participantIDs: [bot.agent.id], existingAgents: [bot.agent])
        let card = try picture(width: 1200, height: 600)
        let screenshot = try imageFile(width: 900, height: 1400)
        for index in 0..<count {
            // Tall screenshots among them, as bots share.
            let attachments = try index % 6 == 3
                ? [repository.importAttachment(from: screenshot, into: group.id, mediaType: "image/png").id] : []
            try repository.append(ChatMessage(conversationID: group.id,
                author: index.isMultiple(of: 3) ? .user : .agent(bot.agent.id),
                body: index == count - 1 ? busyBody(2, card: card) : busyBody(index, card: card), delivery: .delivered,
                attachmentIDs: attachments))
        }
        for index in 0..<4 {
            try repository.append(ChatMessage(conversationID: bot.conversation.id,
                author: index.isMultiple(of: 2) ? .user : .agent(bot.agent.id), body: "Hello \(index)", delivery: .delivered))
        }
        let suite = "transcript-busy-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(homeDirectory: root,
            applicationsDirectory: root, executableSearchDirectories: [], applicationBundleURL: root), defaults: defaults)
        let store = NoodleStore(repository: repository, runtime: runtime, connectsServices: false)
        defer { store.stopMonitoring() }
        XCTAssertTrue(store.storageReady, store.errorMessage ?? "Storage failed")
        try await body(BusyChat(store: store, repository: repository, bot: bot.agent, direct: bot.conversation, group: group))
    }

    /// Whether the newest message of a conversation shows, at the transcript's end and not past it, once the transcript
    /// has come to rest. Prints the geometry it found.
    ///
    /// Rows the lazy stack builds as it reaches the end are laid out on estimated heights first and measured on a later
    /// update. A busy machine can outlast a fixed settle there, which then finds the newest message shown but the content
    /// still taller than it will be, short of its end. So wait for the end (up to 2 s, so the eight switches of a
    /// transcript that never gets there stay inside the watchdog), then settle and make sure it stays.
    private func newestShowsOnceSettled(_ store: NoodleStore, _ conversation: BotConversation, in window: NSWindow,
                                        _ scenario: String) async throws -> Bool {
        try await waitUntil(within: .seconds(2)) { (try? newestShows(store, conversation, in: window)) ?? false }
        try await settle()
        return try newestShows(store, conversation, in: window, scenario)
    }

    /// Whether the newest message of a conversation shows, at the transcript's end and not past it. Prints the geometry
    /// when given a scenario.
    private func newestShows(_ store: NoodleStore, _ conversation: BotConversation, in window: NSWindow,
                             _ scenario: String? = nil) throws -> Bool {
        let scroll = try XCTUnwrap(findScroll(window.contentView!))
        let last = try XCTUnwrap(store.messages(for: conversation).last?.id)
        let shown = TranscriptRenderProbe.shownMessages.contains(last)
        let ids = Set(store.messages(for: conversation).map(\.id))
        let end = scroll.documentView!.frame.height + scroll.contentInsets.top + scroll.contentInsets.bottom - scroll.contentView.bounds.height
        let pastEnd = scroll.contentView.bounds.minY + scroll.contentInsets.top > end + 2
        if let scenario {
            print("[transcript] \(scenario): newest shown=\(shown) pastEnd=\(pastEnd) rows shown=\(TranscriptRenderProbe.shownMessages.intersection(ids).count)"
                + " atBottom=\(atBottom(scroll)) offset=\(scroll.contentView.bounds.minY) viewport=\(scroll.contentView.bounds.height)"
                + " content=\(scroll.documentView!.frame.height) insets=\(scroll.contentInsets.top)/\(scroll.contentInsets.bottom)"
                + " rows=\(TranscriptRenderProbe.transcriptRows) first=\(firstRowIndex(store, conversation) ?? -1)")
        }
        return shown && atBottom(scroll) && !pastEnd
    }

    /// As clicking a busy group in the sidebar: more than a page of messages of mixed heights, the newest a link card.
    /// The first layout runs on estimated row heights; the transcript must still come to rest on its newest message.
    func testOpeningABusyGroupShowsItsNewestMessage() async throws {
        try await withBusyGroup(messages: 160) { chat in
            chat.store.selectedConversationID = chat.group.id
            let window = window(FullTranscriptLayoutFixture(store: chat.store))
            defer { window.close(); window.contentView = nil }
            try await settle()
            var failures: [String] = []
            if try await !newestShowsOnceSettled(chat.store, chat.group, in: window, "opened") { failures.append("opened") }
            for round in 0..<8 {
                chat.store.selectedConversationID = chat.direct.id
                try await Task.sleep(for: .milliseconds(round.isMultiple(of: 2) ? 300 : 40))
                chat.store.selectedConversationID = chat.group.id
                if try await !newestShowsOnceSettled(chat.store, chat.group, in: window, "switched \(round)") {
                    failures.append("switched \(round)")
                }
            }
            XCTAssertTrue(failures.isEmpty, "The newest message did not show after: \(failures.joined(separator: ", "))")
        }
    }

    func testMessagesArrivingAfterAGroupOpensShowTheNewest() async throws {
        try await withBusyGroup(messages: 0) { chat in
            chat.store.selectedConversationID = chat.group.id
            let window = window(FullTranscriptLayoutFixture(store: chat.store))
            defer { window.close(); window.contentView = nil }
            try await settle()
            let card = try picture(width: 1200, height: 600)
            for index in 0..<160 {
                try chat.repository.append(ChatMessage(conversationID: chat.group.id,
                    author: index.isMultiple(of: 3) ? .user : .agent(chat.bot.id), body: busyBody(index == 159 ? 2 : index, card: card),
                    delivery: .delivered))
            }
            chat.store.refreshTranscripts()
            let shows = try await newestShowsOnceSettled(chat.store, chat.group, in: window, "arrived")
            XCTAssertTrue(shows, "The newest message did not show")
        }
    }

    func testANewestMessageThatGrowsAfterShowingStaysInView() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        for grown: CGFloat in [460, 90] {
            let model = GrowingTranscriptModel(count: 160, grownHeight: grown)
            let window = window(GrowingTranscriptFixture(model: model))
            defer { window.close(); window.contentView = nil }
            let last = try XCTUnwrap(model.ids.last)
            // The newest message grows on a later turn of the main thread after it shows, and the transcript follows it
            // after that. A busy machine can outlast a fixed wait there, so wait for the growth and the end (up to 5 s,
            // so both sizes of a transcript that never gets there stay inside the watchdog), then settle and make sure
            // it stays.
            try await waitUntil(within: .seconds(5)) {
                guard let scroll = findScroll(window.contentView!) else { return false }
                return model.grown.contains(last) && model.visible.contains(last) && atBottom(scroll)
            }
            try await settle()
            // Rows lost as they grew come back a moment later (`bringRowsBack`), which ends at the end.
            try await waitUntil(within: .seconds(3)) { model.visible.contains(last) && findScroll(window.contentView!).map(atBottom) == true }
            let scroll = try XCTUnwrap(findScroll(window.contentView!))
            print("[transcript] grown to \(grown): newest shown=\(model.visible.contains(last)) rows shown=\(model.visible.count)"
                + " atBottom=\(atBottom(scroll)) offset=\(scroll.contentView.bounds.minY) viewport=\(scroll.contentView.bounds.height)"
                + " content=\(scroll.documentView!.frame.height)")
            XCTAssertTrue(model.visible.contains(last), "The newest message, grown to \(grown)pt, is out of view")
            XCTAssertTrue(atBottom(scroll), "The transcript, its newest message grown to \(grown)pt, is not at its end")
        }
    }

    /// Opens long chats whose newest messages grow once they showed, and looks at what is really drawn (#951). Without
    /// `bringRowsBack` most of these are blank on a Mac with macOS 27.3 and a Retina display, and one was on GitHub's, with
    /// macOS 26. A busy Mac shows more of it, so what a failed case was doing is printed.
    func testAChatIsNeverBlankWhenItsNewestMessagesGrow() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        struct Case { var grown: CGFloat, rows: Int, delay: Int, count: Int }
        let cases = [Case(grown: 460, rows: 3, delay: 150, count: 160), Case(grown: 800, rows: 3, delay: 150, count: 160),
                     Case(grown: 460, rows: 3, delay: 150, count: 40), Case(grown: 460, rows: 6, delay: 150, count: 160),
                     Case(grown: 460, rows: 1, delay: 150, count: 160), Case(grown: 300, rows: 3, delay: 150, count: 160),
                     Case(grown: 460, rows: 3, delay: 0, count: 160), Case(grown: 460, rows: 12, delay: 150, count: 160),
                     Case(grown: 460, rows: 3, delay: 150, count: 25), Case(grown: 460, rows: 3, delay: 150, count: 60),
                     Case(grown: 800, rows: 2, delay: 400, count: 40), Case(grown: 460, rows: 3, delay: 600, count: 160)]
        // All at once, as each needs a few seconds.
        let models = cases.map { GrowingTranscriptModel(count: $0.count, grownHeight: $0.grown, growing: $0.rows, delay: $0.delay) }
        let windows = models.map { window(GrowingTranscriptFixture(model: $0)) }
        defer { for window in windows { window.close(); window.contentView = nil } }
        func isRight(_ window: NSWindow) throws -> Bool {
            guard let content = window.contentView, let scroll = findScroll(content) else { return false }
            return try drawsMessages(content) && atBottom(scroll)
        }
        // Until what grows has grown and the rows had time to come back.
        try await Task.sleep(for: .seconds(2))
        try await waitUntil(within: .seconds(12)) { try windows.allSatisfy(isRight) }
        for (index, window) in windows.enumerated() {
            let content = try XCTUnwrap(window.contentView)
            let scroll = try XCTUnwrap(findScroll(content)), model = models[index]
            let state = "case \(index + 1), offset \(scroll.contentView.bounds.minY) of \(scroll.documentView!.frame.height), "
                + "\(model.visible.count) rows said to show, \(model.grown.count) of \(model.growing) grown"
            XCTAssertTrue(try drawsMessages(content), "Nothing is drawn: \(state)")
            XCTAssertTrue(atBottom(scroll), "Not at its end: \(state)")
        }
    }

    /// Looks closer at a chat whose rows are said to show but are not drawn (#951): what the window has there, and what
    /// brings them back. It only prints.
    func testWhatABlankChatIsMissing() async throws {
        func look(_ name: String, _ models: [GrowingTranscriptModel]) async throws {
            let windows = models.map { window(GrowingTranscriptFixture(model: $0)) }
            defer { for window in windows { window.close(); window.contentView = nil } }
            try await Task.sleep(for: .seconds(4))
            for (index, window) in windows.enumerated() {
                let content = window.contentView!, scroll = findScroll(content)!, document = scroll.documentView!
                let drawn = try drawsMessages(content)
                print("[951] \(name) chat \(index + 1) (\(models[index].ids.count) messages): drawn=\(drawn) atEnd=\(atBottom(scroll)) said=\(models[index].visible.count)"
                    + " offset=\(scroll.contentView.bounds.minY) of \(document.frame.height) seen=\(window.occlusionState.contains(.visible)) scale=\(window.backingScaleFactor)")
                guard !drawn else { continue }
                func list(_ view: NSView, _ depth: Int) {
                    let place = view.convert(view.bounds, to: scroll.contentView)
                    guard depth < 7, place.intersects(scroll.contentView.bounds) else { return }
                    print("[951]   \(String(repeating: " ", count: depth))\(type(of: view)) \(Int(place.minY))+\(Int(place.height)) hidden=\(view.isHidden)"
                        + " layers=\(view.layer?.sublayers?.count ?? 0) contents=\(view.layer?.contents != nil)")
                    view.subviews.prefix(8).forEach { list($0, depth + 1) }
                }
                list(document, 0)
                func drawnAfter(_ step: String, _ action: () -> Void) async throws -> Bool {
                    action()
                    try await Task.sleep(for: .milliseconds(600))
                    let drawn = try drawsMessages(content)
                    print("[951]   \(step): drawn=\(drawn) offset=\(scroll.contentView.bounds.minY) said=\(models[index].visible.count)")
                    return drawn
                }
                if try await drawnAfter("waiting", {}) { continue }
                if try await drawnAfter("drawn again", { content.needsDisplay = true; document.needsDisplay = true; content.displayIfNeeded() }) { continue }
                if try await drawnAfter("laid out again", { document.needsLayout = true; content.needsLayout = true; content.layoutSubtreeIfNeeded() }) { continue }
                if try await drawnAfter("in front", { window.orderFrontRegardless() }) { continue }
                let end = scroll.contentView.bounds.origin
                func move(_ distance: CGFloat) { scroll.contentView.scroll(to: NSPoint(x: end.x, y: end.y - distance)); scroll.reflectScrolledClipView(scroll.contentView) }
                if try await drawnAfter("one point up", { move(1) }) { continue }
                if try await drawnAfter("and back", { move(0) }) { continue }
                if try await drawnAfter("300 points up", { move(300) }) { move(0); _ = try await drawnAfter("and back from there", {}); continue }
                _ = try await drawnAfter("another size", { window.setContentSize(NSSize(width: 761, height: 620)) })
            }
        }
        func model(_ grown: CGFloat, _ rows: Int, _ delay: Int, _ count: Int) -> GrowingTranscriptModel {
            GrowingTranscriptModel(count: count, grownHeight: grown, growing: rows, delay: delay)
        }
        for round in 1...4 {
            try await look("stacked \(round)", [model(460, 3, 150, 160), model(800, 3, 150, 160), model(460, 3, 150, 40), model(460, 6, 150, 160),
                                                model(460, 1, 150, 160), model(300, 3, 150, 160), model(460, 3, 0, 160), model(460, 12, 150, 160),
                                                model(460, 3, 150, 25), model(460, 3, 150, 60), model(800, 2, 400, 40), model(460, 3, 600, 160)])
        }
        for round in 1...5 { try await look("alone \(round)", [model(460, 3, 150, 40)]) }
        try await look("forty only", (0..<12).map { _ in model(460, 3, 150, 40) })
    }

    private func scrollUp(_ scroll: NSScrollView) async throws {
        wheel(scroll, delta: 0, phase: 1)
        for _ in 0..<12 {
            wheel(scroll, delta: 200, phase: 2)
            try await Task.sleep(for: .milliseconds(20))
        }
        wheel(scroll, delta: 0, phase: 4)
        try await Task.sleep(for: .milliseconds(200))
    }

    /// Scrolled up, a chat stays where the person left it, whatever grows at its end.
    func testAChatScrolledUpStaysThereWhileItsNewestMessagesGrow() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let model = GrowingTranscriptModel(count: 160, grownHeight: 460, growing: 3, delay: 1_500)
        let window = window(GrowingTranscriptFixture(model: model))
        defer { window.close(); window.contentView = nil }
        try await settle()
        let scroll = try XCTUnwrap(findScroll(try XCTUnwrap(window.contentView)))
        let end = scroll.contentView.bounds.minY
        try await scrollUp(scroll)
        let left = scroll.contentView.bounds.minY
        XCTAssertLessThan(left, end - 500, "The test did not scroll")
        try await waitUntil(within: .seconds(4)) { !model.grown.isEmpty }
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertFalse(model.grown.isEmpty, "Nothing grew")
        XCTAssertEqual(scroll.contentView.bounds.minY, left, accuracy: 1)
    }

    /// Someone who scrolls up just after the rows came back is not pulled down to the end again.
    func testScrollingUpRightAfterTheRowsCameBackStaysThere() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let model = GrowingTranscriptModel(count: 160, grownHeight: 460, growing: 6, delay: 150)
        let window = window(GrowingTranscriptFixture(model: model))
        defer { window.close(); window.contentView = nil }
        let content = try XCTUnwrap(window.contentView)
        try await waitUntil(within: .seconds(6)) { model.grown.count >= 2 }
        try await Task.sleep(for: .milliseconds(300))
        try await waitUntil(within: .seconds(6)) { try drawsMessages(content) }
        let scroll = try XCTUnwrap(findScroll(content)), end = scroll.contentView.bounds.minY
        try await scrollUp(scroll)
        XCTAssertLessThan(scroll.contentView.bounds.minY, end - 500, "The test did not scroll")
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertFalse(atBottom(scroll), "Pulled back to the end")
        XCTAssertTrue(try drawsMessages(content))
    }

    /// What was said elsewhere goes in above the newest messages, also above what is on screen (#974): the chat stays at its
    /// end and shows it.
    func testMessagesGoingInAboveTheScreenLeaveTheChatAtItsEnd() async throws {
        let timeout = watchdog()
        defer { timeout.cancel() }
        let model = GrowingTranscriptModel(count: 160, grownHeight: 200, growing: 0, delay: 0)
        let window = window(GrowingTranscriptFixture(model: model))
        defer { window.close(); window.contentView = nil }
        let content = try XCTUnwrap(window.contentView)
        try await settle()
        for place in [2, 12] {
            model.ids.insert(contentsOf: [UUID(), UUID()], at: model.ids.count - place)
            try await settle()
            let scroll = try XCTUnwrap(findScroll(content))
            try await waitUntil(within: .seconds(3)) { try drawsMessages(content) && atBottom(scroll) }
            XCTAssertTrue(try drawsMessages(content), "Put in \(place) from the end: nothing is drawn")
            XCTAssertTrue(atBottom(scroll), "Put in \(place) from the end: not at its end")
            XCTAssertTrue(model.visible.contains(try XCTUnwrap(model.ids.last)))
        }
    }

    /// Whether any of the fixture's blue is in the window's own picture.
    private func drawsMessages(_ view: NSView) throws -> Bool {
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        for y in stride(from: 0, to: picture.pixelsHigh, by: 16) {
            for x in stride(from: 0, to: picture.pixelsWide, by: 40) {
                if let color = picture.colorAt(x: x, y: y), color.blueComponent - color.redComponent > 0.05 { return true }
            }
        }
        return false
    }

    private func findScroll(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.findScroll($0) }.first
    }

    private func atBottom(_ scroll: NSScrollView) -> Bool {
        TranscriptScrollMetrics(contentOffset: scroll.contentView.bounds.minY,
            contentHeight: scroll.documentView!.frame.height, viewportHeight: scroll.contentView.bounds.height,
            topInset: scroll.contentInsets.top, bottomInset: scroll.contentInsets.bottom).isAtBottom
    }

    private func wheel(_ scroll: NSScrollView, delta: Int32, phase: Int64) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
            wheel1: delta, wheel2: 0, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
    }
}

@MainActor private final class ThumbnailLayoutModel: ObservableObject {
    @Published var shouldLoad = false
    var height: CGFloat = 0
}

private struct ThumbnailLayoutFixture: View {
    @ObservedObject var model: ThumbnailLayoutModel
    let attachment: ConversationAttachment
    let file: URL
    var body: some View {
        AttachmentInlinePreview(attachment: attachment, fileURL: file, shouldLoad: model.shouldLoad,
            isSelected: false, select: {}, preview: {})
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.height = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor private final class TranscriptLayoutModel: ObservableObject {
    @Published var rows: [ConversationAttachment]
    @Published var shouldLoad = false
    @Published var overlayHeight: CGFloat = 70
    let file: URL
    var visible: Set<UUID> = []
    var saved = TranscriptViewport()
    init(rows: [ConversationAttachment], file: URL) { self.rows = rows; self.file = file }
}

private struct TranscriptLayoutFixture: View {
    @ObservedObject var model: TranscriptLayoutModel
    var body: some View {
        TranscriptScrollView(initialViewport: TranscriptViewport(), lastMessageID: model.rows.last?.id,
            lastMessageIsFromUser: false, bottomOverlayHeight: model.overlayHeight,
            saveViewport: { model.saved = $0 }) {
            ForEach(model.rows) { attachment in
                TranscriptAttachmentRow(model: model, attachment: attachment)
                    .id(TranscriptScrollTarget.message(attachment.id))
            }
        }
    }
}

private struct TranscriptAttachmentRow: View {
    @ObservedObject var model: TranscriptLayoutModel
    let attachment: ConversationAttachment
    @State private var visible = false
    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("A selectable message with a marked screenshot.").textSelection(.enabled)
                AttachmentInlinePreview(attachment: attachment, fileURL: model.file,
                    shouldLoad: visible && model.shouldLoad, isSelected: false, select: {}, preview: {})
            }
            Spacer(minLength: 120)
        }
        .onScrollVisibilityChange(threshold: 0.01) {
            visible = $0
            if $0 { model.visible.insert(attachment.id) } else { model.visible.remove(attachment.id) }
        }
        .onDisappear { model.visible.remove(attachment.id) }
    }
}

private struct FullTranscriptLayoutFixture: View {
    let store: NoodleStore
    @State private var preview = AttachmentPreviewController()
    var body: some View {
        if let conversation = store.selectedConversation {
            ChatView(conversation: conversation, attachmentPreview: preview)
                .environment(store)
        }
    }
}

/// Rows of varied heights whose last few grow or shrink once shown, as a picture only the Hub has does when it comes.
@MainActor @Observable private final class GrowingTranscriptModel {
    var ids: [UUID]
    let grownHeight: CGFloat
    @ObservationIgnored var visible: Set<UUID> = []
    /// Rows that have taken their grown height.
    @ObservationIgnored var grown: Set<UUID> = []
    /// How many of the newest grow, and how many milliseconds after they show.
    let growing: Int, delay: Int
    init(count: Int, grownHeight: CGFloat, growing: Int = 3, delay: Int = 150) {
        ids = (0..<count).map { _ in UUID() }
        self.grownHeight = grownHeight
        self.growing = growing
        self.delay = delay
    }
}

private struct GrowingTranscriptFixture: View {
    let model: GrowingTranscriptModel
    var body: some View {
        TranscriptScrollView(initialViewport: TranscriptViewport(), lastMessageID: model.ids.last,
            lastMessageIsFromUser: false, bottomOverlayHeight: 70, saveViewport: { _ in }) {
            ForEach(Array(model.ids.enumerated()), id: \.element) { index, id in
                GrowingTranscriptRow(model: model, id: id, index: index, grows: index >= model.ids.count - model.growing)
                    .id(TranscriptScrollTarget.message(id))
            }
        }
    }
}

private struct GrowingTranscriptRow: View {
    let model: GrowingTranscriptModel
    let id: UUID
    let index: Int
    let grows: Bool
    @State private var loaded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Message \(index)")
            Color.blue.opacity(0.2)
                .frame(width: 300, height: grows ? (loaded ? model.grownHeight : 200) : CGFloat(30 + (index * 37) % 220))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if visible { model.visible.insert(id) } else { model.visible.remove(id) }
            guard visible, grows, !loaded else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(model.delay))
                loaded = true
                model.grown.insert(id)
            }
        }
    }
}

@MainActor private final class ReactionLayoutModel: ObservableObject {
    var height: CGFloat = 0
}

private struct ReactionLayoutFixture: View {
    let store: NoodleStore
    let conversation: BotConversation
    let messageID: UUID
    @ObservedObject var model: ReactionLayoutModel
    @State private var selectedAttachmentID: UUID?
    var body: some View {
        if let message = store.messages(for: conversation).first(where: { $0.id == messageID }) {
            MessageBubble(message: message, hasConversationBackground: false,
                selectedAttachmentID: $selectedAttachmentID, previewAttachment: { _, _ in }, showAgentProfile: nil)
                .environment(store)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.height = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
