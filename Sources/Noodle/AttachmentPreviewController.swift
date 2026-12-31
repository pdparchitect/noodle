// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import QuickLookUI
import ScreenCaptureKit
import SwiftUI
import Observation
import ProductIdentity
import NoodleCore

/// Keep one native preview owner outside the changing conversation detail.
/// Both ordinary attachments and annotations must use this same mounted owner.
struct AttachmentPreviewScope<Content: View>: View {
    let conversationID: UUID?
    @ViewBuilder var content: (AttachmentPreviewController) -> Content
    @State private var controller = AttachmentPreviewController()

    var body: some View {
        content(controller)
            .background(AttachmentPreviewHost(controller: controller))
            .onChange(of: conversationID) { _, _ in controller.close() }
            .onDisappear { controller.close() }
    }
}

/// The native view controller participates in SwiftUI's actual view hierarchy,
/// giving Quick Look a stable responder owner without replacing window delegates.
struct AttachmentPreviewHost: View {
    let controller: AttachmentPreviewController
    var body: some View {
        AttachmentPreviewMount(controller: controller)
            .id(ObjectIdentifier(controller))
    }
}

/// Key a mount to its controller so replacing the window's owner also replaces
/// the AppKit responder, even if SwiftUI reuses the surrounding view hierarchy.
private struct AttachmentPreviewMount: NSViewControllerRepresentable {
    let controller: AttachmentPreviewController
    func makeNSViewController(context: Context) -> AttachmentPreviewController { controller }
    func updateNSViewController(_ controller: AttachmentPreviewController, context: Context) {}
    static func dismantleNSViewController(_ controller: AttachmentPreviewController, coordinator: ()) { controller.detach() }
}

@MainActor private final class AttachmentPreviewHostView: NSView {
    weak var owner: AttachmentPreviewController?
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { owner?.attach(to: window) } else { owner?.detach() }
    }
}

@MainActor final class AttachmentPreviewController: NSViewController,
    @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate, NSPopoverDelegate, PreviewAnnotationTarget {
    struct PointPreview {
        let anchor: CGPoint
        let region: AttachmentAnnotation.Region
        let png: Data
        let title: String
        let detail: String?
        let windowName: String
        let attribution: String
    }

    struct Pending {
        let source: ConversationAttachment
        var quote: String?
        var sourceMessageID: UUID?
        var region: AttachmentAnnotation.Region?
        var file: String { source.originalFilename }
    }
    private final class Item: NSObject, QLPreviewItem {
        let previewItemURL: URL?
        let previewItemTitle: String?
        init(url: URL, title: String) { previewItemURL = url; previewItemTitle = title }
    }
    private static weak var active: AttachmentPreviewController?
    private static let conversationEditors = NSHashTable<AttachmentPreviewController>.weakObjects()

    static func containsPreviewWindow(_ window: NSWindow?) -> Bool {
        if window?.identifier?.rawValue == "NoodleScreenCapture" { return true }
        if let window, conversationEditors.allObjects.contains(where: {
            window === $0.overlay || window === $0.commentPopover?.contentViewController?.view.window ||
                window === $0.closingPopover?.contentViewController?.view.window
        }) { return true }
        guard let window, let owner = active else { return false }
        return window === owner.panel || window === owner.overlay ||
            window === owner.annotationPreview.window ||
            window === owner.commentPopover?.contentViewController?.view.window ||
            window === owner.closingPopover?.contentViewController?.view.window
    }
    private weak var hostWindow: NSWindow?
    private weak var previewResponder: NSResponder?
    private weak var hostResponder: NSResponder?
    /// The files of one message, paged through in Quick Look, and the one opened.
    private var items: [Item] = []
    private var sources: [ConversationAttachment] = []
    private var startIndex = 0
    private var save: ((AttachmentAnnotation, Data, ConversationAttachment) throws -> Void)?
    private(set) var operation: Task<Void, Never>?
    var reportError: ((Error) -> Void)?
    private var generation = UUID()
    private var isDismissing = false
    private var openedAt = Date.distantPast
    private var monitor: Any?
    private var annotationEscapeDown = false
    private var windowSession: PreviewWindowSession?
    private let lifecycleLog = ProductLog(.app, .display)
    let annotationPreview = AnnotationPreviewController()
    var panel: QLPreviewPanel?
    private weak var conversationWindow: NSWindow?
    var annotationWindow: NSWindow? { conversationWindow ?? panel }
    var isConversationAnnotation: Bool { conversationWindow != nil }
    var conversationCanvas: AnnotationRegionCanvas?
    var onAnnotationStateChange: (() -> Void)?
    var focusConversationComposer: (() -> Void)?
    var hasPendingAnnotation: Bool { busy || pending != nil || commentPanel != nil || closingPopover != nil || overlay != nil || conversationCanvas != nil }
    var commentPanel: NSPanel?
    var commentPopover: NSPopover?
    private var closingPopover: NSPopover?
    private var finishAfterPopoverClose: (() -> Void)?
    var overlay: NSPanel?
    var commentInput: NSTextView?
    let commentCompletion = ComposerNameCompletion()
    var pending: Pending?
    var pendingImage: NSImage?
    var pointPreview: PointPreview?
    var textAnchorInPreview: NSPoint?
    private var lastPointerInPreview: NSPoint?
    var busy = false { didSet { updateCommands() } }

    /// Follows Quick Look's own paging once it shows our items.
    private var index: Int {
        if let panel, ownsPanel, items.indices.contains(panel.currentPreviewItemIndex) { return panel.currentPreviewItemIndex }
        return startIndex
    }
    private var source: ConversationAttachment? { attachment(at: index) }
    var currentURL: URL? { items.indices.contains(index) ? items[index].previewItemURL : nil }
    func attachment(at index: Int) -> ConversationAttachment? { sources.indices.contains(index) ? sources[index] : nil }
    var canAnnotate: Bool {
        source != nil && panel?.isVisible == true && NSApp.keyWindow === panel && ownsPanel &&
            !busy && commentPanel == nil && closingPopover == nil && overlay == nil && NSApp.modalWindow == nil && panel?.attachedSheet == nil
    }
    private var ownsPanel: Bool {
        guard let panel else { return false }
        return panel.currentController as? AttachmentPreviewController === self
    }

    override func loadView() {
        let host = AttachmentPreviewHostView(frame: .zero)
        host.owner = self
        view = host
    }
    func attach(to window: NSWindow) {
        guard hostWindow !== window else { return }
        close()
        hostWindow = window
    }
    func detach() {
        close()
        hostWindow = nil
    }
    func resolveHostWindow() -> NSWindow? {
        // Resolve the live hierarchy even after a SwiftUI remount that did not
        // deliver a distinct viewDidMoveToWindow callback.
        if isViewLoaded, let window = view.window { attach(to: window) }
        return hostWindow
    }
    /// `gallery` holds the other files of the same message, including this one, to page through.
    func show(_ attachment: ConversationAttachment, url: URL,
              gallery: [(ConversationAttachment, URL)] = [],
              edit: ((ConversationAttachment, String) throws -> ConversationAttachment)? = nil,
              canEdit: @escaping (ConversationAttachment) -> Bool = { _ in false },
              save: @escaping (AttachmentAnnotation, Data, ConversationAttachment) throws -> Void) {
        guard let hostWindow = resolveHostWindow() else { return }
        if attachment.annotation == nil, url.isFileURL, !FileManager.default.isReadableFile(atPath: url.path) {
            close()
            showAnnotationError(CocoaError(.fileReadNoSuchFile))
            return
        }
        trace("show requested")
        if Self.active !== self { Self.active?.close() }
        if attachment.annotation != nil {
            close()
            Self.active = self
            annotationPreview.show(attachment, url: url, relativeTo: hostWindow, edit: edit, canEdit: canEdit)
            updateCommands()
            return
        }
        present(url, title: attachment.originalFilename, in: hostWindow) {
            self.save = save
            let entries = gallery.filter { $0.0.id == attachment.id || FileManager.default.isReadableFile(atPath: $0.1.path) }
            if let start = entries.firstIndex(where: { $0.0.id == attachment.id }) { stage(entries, at: start) }
            else { stage([(attachment, url)], at: 0) }
        }
    }
    /// A web link from the conversation, through the bookmark Quick Look renders.
    /// Its link attachment is saved only with an annotation, alongside the note.
    func showLink(_ link: URL, conversationID: UUID,
                  save: @escaping (AttachmentAnnotation, Data, ConversationAttachment, Data) throws -> Void) {
        guard let hostWindow = resolveHostWindow() else { return }
        let bookmark: URL, source: ConversationAttachment, sourceData: Data
        do {
            bookmark = try WebLinkPreview.bookmark(for: link)
            (source, sourceData) = try WebLinkPreview.source(for: link, conversationID: conversationID)
        } catch { reportError?(error); return }
        trace("link requested")
        if Self.active !== self { Self.active?.close() }
        let title = link.host ?? link.absoluteString
        present(bookmark, title: title, in: hostWindow) {
            self.save = { note, content, source in try save(note, content, source, sourceData) }
            stageLink(bookmark, title: title, source: source)
        }
    }
    func stageLink(_ bookmark: URL, title: String, source: ConversationAttachment) {
        items = [items.first { $0.previewItemURL == bookmark && $0.previewItemTitle == title } ?? Item(url: bookmark, title: title)]
        sources = [source]; startIndex = 0
    }
    /// `load` stages the items. It runs once this controller is the active owner.
    private func present(_ url: URL, title: String, in hostWindow: NSWindow, load: () -> Void) {
        annotationPreview.close()
        dismissAnnotation()
        QuickLookWebNavigation.install()
        guard let preview = QLPreviewPanel.shared() else { return }
        let reusingPreview = preview.isVisible && ownsPanel && windowSession != nil
        if currentURL != url { lastPointerInPreview = nil }
        // QL searches the responder chain during key/main-window changes. Its
        // requested item must already exist before that search starts.
        Self.active = self
        load()
        panel = preview
        if !reusingPreview {
            if hostWindow.firstResponder !== view { hostResponder = hostWindow.firstResponder }
            hostWindow.makeKeyAndOrderFront(nil)
            hostWindow.makeMain()
            hostWindow.makeFirstResponder(view)
        }
        // Do not activate the host when switching items in a visible preview:
        // Quick Look can close in response, invalidating the new item mid-open.
        if windowSession == nil {
            windowSession = PreviewWindowSession(window: preview) { [weak self] in
                self?.finishPreviewSession()
            }
        }
        if !reusingPreview {
            // We just changed the host's first responder. Acquire control and
            // restore the data source before showing a previously closed panel.
            preview.updateController()
            if !ownsPanel {
                preview.makeKeyAndOrderFront(nil)
                if !ownsPanel { preview.updateController() }
            }
        }
        guard ownsPanel else { close(); return }
        // A closed shared panel can retain its controller while its data source
        // was cleared by the close/handoff. Rebind on every successful open.
        configurePreviewPanel(preview)
        // reloadData already loads a changed item. Refreshing it immediately
        // starts another extension request while Quick Look is still activating
        // the first display bundle, which can abort during its teardown.
        preview.reloadData()
        preview.currentPreviewItemIndex = startIndex
        preview.title = title
        openedAt = Date()
        preview.makeKeyAndOrderFront(nil)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown],
                handler: eventMonitorHandler())
        }
        updateCommands()
    }
    func stage(_ entries: [(ConversationAttachment, URL)], at index: Int) {
        // Attachment files are immutable. Keep the same items on repeated clicks
        // so an in-flight extension preview is not discarded and loaded again.
        let loaded = items
        items = entries.map { source, url in
            loaded.first { $0.previewItemURL == url && $0.previewItemTitle == source.originalFilename }
                ?? Item(url: url, title: source.originalFilename)
        }
        sources = entries.map(\.0); startIndex = index
    }
    /// Use the shared editor with an in-memory conversation source. Nothing is
    /// persisted until Save, and this session never acquires Quick Look control.
    func annotateConversation(in window: NSWindow, source: ConversationAttachment, quote: String?,
                              messageID: UUID? = nil, snapshot: NSImage? = nil, point: PointPreview? = nil,
                              save: @escaping (AttachmentAnnotation, Data, ConversationAttachment) throws -> Void) {
        close()
        conversationWindow = window
        Self.conversationEditors.add(self)
        previewResponder = window.firstResponder
        self.save = save
        pending = Pending(source: source, quote: quote, sourceMessageID: messageID)
        pendingImage = snapshot
        pointPreview = point
        pending?.region = point?.region
        textAnchorInPreview = AnnotationPopoverAnchor.point(in: window.frame,
            screenPointer: NSEvent.mouseLocation, lastPoint: nil)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp], handler: eventMonitorHandler())
        }
        if let snapshot { showRegion(image: snapshot, frame: window.frame) }
        else { showComment() }
    }

    func close() {
        trace("close requested")
        annotationPreview.close()
        if ownsPanel, let windowSession {
            windowSession.close()
        } else {
            finishPreviewSession()
        }
    }
    private func finishPreviewSession() {
        trace("session finished")
        windowSession?.invalidate(); windowSession = nil
        dismissAnnotation()
        // This also runs inside the native close notification. Do not order
        // out, show, or reconfigure QL here: its own close is already underway.
        // Native endPreviewPanelControl is responsible for releasing bindings.
        items = []; sources = []; startIndex = 0; save = nil; conversationWindow = nil
        Self.conversationEditors.remove(self)
        lastPointerInPreview = nil
        if hostWindow?.firstResponder === view { hostWindow?.makeFirstResponder(hostResponder) }
        hostResponder = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        annotationEscapeDown = false
        if Self.active === self { Self.active = nil }
        updateCommands()
    }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { !items.isEmpty }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        trace("native control acquired")
        configurePreviewPanel(panel)
    }
    func configurePreviewPanel(_ panel: QLPreviewPanel) {
        self.panel = panel; panel.dataSource = self; panel.delegate = self
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        releasePreviewPanel(panel)
    }
    func releasePreviewPanel(_ panel: QLPreviewPanel) {
        trace("native control released")
        if panel.dataSource as? AttachmentPreviewController === self { panel.dataSource = nil }
        if panel.delegate as? AttachmentPreviewController === self { panel.delegate = nil }
        // QL can order out without NSWindow.willClose. End that session without
        // issuing another close; never clean up a visible control handoff.
        let token = generation
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.generation == token, Self.active === self,
                  self.windowSession != nil, !panel.isVisible else { return }
            self.finishPreviewSession()
        }
        updateCommands()
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem { items[index] }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool { false }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === panel { previewWillStartClosing() }
        return true
    }
    private func previewWillStartClosing() {
        trace("native close starting")
        // Cancel a queued annotation focus return before the native fade, when
        // isVisible may still be true. Do not start another window operation.
        generation = UUID(); operation?.cancel(); operation = nil
    }
    func windowDidBecomeKey(_ notification: Notification) { updateCommands() }
    func windowDidResignKey(_ notification: Notification) { updateCommands() }
    func windowDidMove(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        positionComment()
    }
    func windowDidResize(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        // The frozen snapshot stays fixed; cancel a region gesture if its source
        // window changes size so the selected coordinates can never drift.
        if overlay != nil { cancelAnnotation() } else { positionComment() }
    }
    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover else { return }
        if popover === closingPopover {
            let finish = finishAfterPopoverClose
            popover.delegate = nil; closingPopover = nil; finishAfterPopoverClose = nil
            finish?()
        } else if popover === commentPopover {
            cancelAnnotation()
        }
    }
    func popoverDidShow(_ notification: Notification) {
        guard let content = commentPopover?.contentViewController?.view, let commentInput else { return }
        content.window?.title = "Add annotation"
        content.window?.makeKey(); content.window?.makeFirstResponder(commentInput)
    }
    func updateCommands() {
        onAnnotationStateChange?()
        if NSApp.keyWindow?.identifier?.rawValue == "NoodleScreenCapture" { return }
        guard Self.active === self || AnnotationCommandsState.shared.owner === self else { return }
        AnnotationCommandsState.shared.owner = Self.active
        AnnotationCommandsState.shared.enabled = canAnnotate
    }
    /// The exact boundary installed in AppKit, including weak-owner behavior.
    /// A nil result means the event must never reach the native preview.
    func eventMonitorHandler() -> (NSEvent) -> NSEvent? {
        { [weak self] event in
            guard let self else { return event }
            // Do not coalesce handle's nil: it tells AppKit the annotation
            // consumed this event. Forwarding it also dismisses Quick Look.
            return self.handle(event)
        }
    }
    func handle(_ event: NSEvent) -> NSEvent? {
        // Consume the whole Escape press, including repeats that arrive after
        // the editor has disappeared. They must not close the underlying QL.
        if event.type == .keyUp, event.keyCode == 53 {
            let consumed = annotationEscapeDown
            annotationEscapeDown = false
            if consumed, conversationWindow == nil, items.isEmpty, !hasPendingAnnotation, let monitor {
                NSEvent.removeMonitor(monitor); self.monitor = nil
            }
            return consumed ? nil : event
        }
        if event.type == .keyDown, event.keyCode == 53, annotationEscapeDown { return nil }
        guard let window = event.window, window === annotationWindow || window === overlay ||
                window === commentPopover?.contentViewController?.view.window ||
                window === closingPopover?.contentViewController?.view.window else { return event }
        if event.type == .keyUp { return event }
        if event.type != .keyDown {
            if window === panel, pending == nil, !busy {
                let point = window.convertPoint(toScreen: event.locationInWindow)
                lastPointerInPreview = NSPoint(x: point.x - window.frame.minX, y: point.y - window.frame.minY)
            }
            return event
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        // Give the list first refusal before Escape cancels the popover or
        // Return saves a point. This monitor can precede the editor's own.
        if let input = commentInput, input.window === window, window.firstResponder === input,
           [53, 36, 76].contains(event.keyCode), commentCompletion.handle(event) {
            if event.keyCode == 53 { annotationEscapeDown = true }
            return nil
        }
        if event.keyCode == 53, pending != nil || busy || closingPopover != nil {
            annotationEscapeDown = true
            if closingPopover == nil { cancelAnnotation() }
            return nil
        }
        if window === panel, event.keyCode == 53 ||
            (flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w") {
            previewWillStartClosing()
            return event
        }
        let bindings = KeyboardBindings.shared
        let pointReturn = pointPreview != nil && flags.isEmpty && (event.keyCode == 36 || event.keyCode == 76) &&
            commentInput?.hasMarkedText() != true
        if commentPopover != nil, pointReturn || bindings.matches(.saveAnnotation, event: event) {
            if !event.isARepeat { saveComment() }; return nil
        }
        // The popover shares QL's responder owner with the chat. SwiftUI can
        // retain the attachment card's Space action across that window handoff.
        // Deliver text entry to NSTextView before it can reopen the attachment
        // (and dismiss its annotation), preserving selection and input methods.
        if event.keyCode == 49, flags.intersection([.command, .control]).isEmpty,
           let input = commentInput, input.window === window, window.firstResponder === input {
            input.keyDown(with: event)
            return nil
        }
        guard canAnnotate, !event.isARepeat else { return event }
        if bindings.matches(.annotateSelection, event: event) { annotate(); return nil }
        if bindings.matches(.annotateRegion, event: event) { startRegion(); return nil }
        return event
    }
    @objc func annotate() {
        guard canAnnotate, let source else { return }
        if source.mediaType.hasPrefix("image/") { startRegion(); return }
        captureSelection()
    }
    private func prepareAnnotation() {
        previewResponder = panel?.firstResponder
        if let panel {
            textAnchorInPreview = AnnotationPopoverAnchor.point(in: panel.frame,
                screenPointer: NSEvent.mouseLocation, lastPoint: lastPointerInPreview)
        }
        busy = true
    }
    struct PreparedAnnotation {
        var quote: String? = nil
        var image: NSImage? = nil
        var frame: NSRect? = nil
    }

    /// One preparation owns both its async result and its UI callbacks. Closing,
    /// navigation, and another preparation all invalidate that ownership.
    func prepareAnnotationContent(
        source: ConversationAttachment,
        isCurrent: @escaping @MainActor () -> Bool,
        load: @escaping @MainActor (@escaping @MainActor () -> Bool) async throws -> PreparedAnnotation,
        present: @escaping @MainActor (PreparedAnnotation) -> Void
    ) {
        operation?.cancel()
        generation = UUID()
        let token = generation
        pending = nil; pendingImage = nil; busy = true
        let current: @MainActor () -> Bool = { [weak self] in
            self?.generation == token && isCurrent()
        }
        operation = Task { @MainActor [weak self] in
            do {
                let content = try await load(current)
                guard let self, self.generation == token else { return }
                self.busy = false
                guard !Task.isCancelled, current() else { return }
                self.pending = Pending(source: source, quote: content.quote)
                self.pendingImage = content.image
                present(content)
            } catch {
                guard let self, self.generation == token else { return }
                self.busy = false
                if !Task.isCancelled, current(), !(error is CancellationError) { self.showAnnotationError(error) }
            }
        }
    }

    private func captureSelection() {
        guard let source, let panel else { return }
        prepareAnnotation()
        let board = NSPasteboard.general
        let oldCount = board.changeCount
        let oldItems = (board.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
        guard board.changeCount == oldCount else {
            busy = false
            showAnnotationError(CaptureError.clipboardChanged)
            return
        }
        let sent = NSApp.sendAction(NSSelectorFromString("copy:"), to: nil, from: self)
        let expected = currentURL
        prepareAnnotationContent(source: source, isCurrent: { [weak self] in
            self?.ownsPanel == true && panel.isVisible && NSApp.keyWindow === panel && self?.currentURL == expected
        }, load: { current in
            var copied: String?
            if sent {
                for _ in 0..<20 {
                    // Preserve all clipboard formats and only restore the copy
                    // while the same preview still owns this preparation.
                    if board.changeCount != oldCount {
                        if !Task.isCancelled, current() {
                            let count = board.changeCount
                            let value = board.string(forType: .string)
                            let restored = oldItems.map { values in
                                let item = NSPasteboardItem()
                                for (type, data) in values { item.setData(data, forType: type) }
                                return item
                            }
                            if board.changeCount == count {
                                copied = value
                                board.clearContents()
                                if !restored.isEmpty { board.writeObjects(restored) }
                            }
                        }
                        break
                    }
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
            return PreparedAnnotation(quote: copied.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })
        }, present: { [weak self] content in
            self?.showComment(message: content.quote == nil ? "Whole attachment · no selected text" : nil)
        })
    }

    @objc func startRegion() {
        guard canAnnotate, let panel, let source else { return }
        prepareAnnotation()
        let openedAt = openedAt, expected = currentURL
        prepareAnnotationContent(source: source, isCurrent: { [weak self] in
            guard let self else { return false }
            return panel.isVisible && NSApp.keyWindow === panel && self.ownsPanel &&
                panel.currentPreviewItem?.previewItemURL == expected && self.currentURL == expected
        }, load: { current in
            // Capture only our process. QL has no public ready notification, so
            // wait through its crossfade and retry if its frame changes in flight.
            let remaining = max(0, 0.8 - Date().timeIntervalSince(openedAt))
            if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
            for _ in 0..<4 {
                guard current() else { throw CancellationError() }
                let captureFrame = panel.frame
                try await Task.sleep(for: .milliseconds(150))
                guard current() else { throw CancellationError() }
                if panel.frame != captureFrame { continue }
                let content = try await SCShareableContent.currentProcess
                guard let window = content.windows.first(where: { $0.windowID == CGWindowID(panel.windowNumber) }) else {
                    throw CaptureError.unavailable
                }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                let scale = min(panel.backingScaleFactor, 2)
                config.width = max(1, Int(window.frame.width * scale))
                config.height = max(1, Int(window.frame.height * scale))
                config.showsCursor = false; config.ignoreShadowsSingleWindow = true; config.scalesToFit = true
                config.includeChildWindows = false; config.captureResolution = .best
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard current() else { throw CancellationError() }
                if panel.frame != captureFrame { continue }
                return PreparedAnnotation(image: NSImage(cgImage: image, size: captureFrame.size), frame: captureFrame)
            }
            throw CaptureError.previewChanged
        }, present: { [weak self] content in
            guard let image = content.image, let frame = content.frame else { return }
            self?.showRegion(image: image, frame: frame)
        })
    }
    enum CaptureError: LocalizedError {
        case unavailable, previewChanged, clipboardChanged
        var errorDescription: String? {
            switch self {
            case .unavailable: return "The preview could not be captured. Reopen the attachment and try again."
            case .previewChanged: return "The preview is still changing size. Let it finish, then try annotating the region again."
            case .clipboardChanged: return "The clipboard changed while preparing the selection. Try adding the annotation again."
            }
        }
    }
    func showAnnotationError(_ error: Error) {
        if let reportError { reportError(error); return }
        let alert = NSAlert(); alert.messageText = "Attachment action couldn’t be completed"
        alert.informativeText = error.localizedDescription
        if let window = commentPopover?.contentViewController?.view.window ?? annotationWindow ?? hostWindow {
            alert.beginSheetModal(for: window) { _ in }
        }
    }
    @objc func saveComment() {
        guard let pending, let commentInput, let save else { return }
        let text = commentInput.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = AttachmentAnnotation(source: pending.source, quote: pending.quote,
            comment: text.isEmpty ? pointPreview?.windowName ?? "" : text, region: pending.region,
            sourceMessageID: pending.sourceMessageID, pointContext: pointPreview?.attribution)
        guard note.isValid else { NSSound.beep(); return }
        do {
            try save(note, pointPreview?.png ?? AnnotationContent.data(for: note, snapshot: pendingImage), pending.source)
            dismissAnnotation(returnFocus: true, saved: true)
        } catch { showAnnotationError(error) }
    }
    @objc func cancelAnnotation() {
        trace("annotation cancelled")
        dismissAnnotation(returnFocus: true)
    }
    func dismissAnnotation(returnFocus: Bool = false, saved: Bool = false) {
        guard !isDismissing else { return }
        if returnFocus {
            guard closingPopover == nil,
                  pending != nil || busy || commentPopover != nil || overlay != nil || conversationCanvas != nil else { return }
        }
        isDismissing = true
        defer { isDismissing = false }
        generation = UUID(); operation?.cancel(); operation = nil
        let token = generation
        let responder = previewResponder
        let expectedURL = currentURL
        let conversation = conversationWindow
        let restore: @MainActor @Sendable () -> Void = { [weak self] in
            if let conversation, let self, self.generation == token, NSApp.isActive,
               conversation.isVisible, !self.hasPendingAnnotation, conversation.attachedSheet == nil {
                conversation.makeKey()
                // Wait for the popover to finish closing before asking SwiftUI
                // to focus the composer; its teardown can otherwise reclaim focus.
                if saved, let focusComposer = self.focusConversationComposer { focusComposer() }
                else if let responder { conversation.makeFirstResponder(responder) }
                return
            }
            guard let self, self.generation == token, Self.active === self,
                  NSApp.isActive, let panel = self.panel, panel.isVisible,
                  let expectedURL, self.currentURL == expectedURL,
                  self.pending == nil, !self.busy, self.commentPopover == nil,
                  self.closingPopover == nil, self.overlay == nil,
                  self.ownsPanel || panel.currentController == nil else { return }
            if !self.ownsPanel { panel.updateController() }
            guard self.ownsPanel else { return }
            if panel.dataSource as? AttachmentPreviewController !== self {
                self.configurePreviewPanel(panel)
                panel.reloadData()
            }
            self.trace("annotation focus return")
            panel.makeKey()
            if let responder { panel.makeFirstResponder(responder) }
            self.updateCommands()
        }
        // Explicit preview close/navigation cancels any pending focus return.
        closingPopover?.delegate = nil
        closingPopover = nil; finishAfterPopoverClose = nil
        let popover = commentPopover
        let children = [commentPanel, overlay].compactMap { $0 }
        commentPopover = nil
        commentCompletion.detach()
        commentInput = nil; pending = nil; pendingImage = nil; pointPreview = nil
        textAnchorInPreview = nil; previewResponder = nil; busy = false
        let finish = { [weak self] in
            guard let self, self.generation == token else { return }
            // Retain the anchor and overlay until the popover has actually
            // closed, so removing a parent cannot interrupt its animation.
            for child in children {
                child.delegate = nil; child.parent?.removeChildWindow(child); child.orderOut(nil)
            }
            self.commentPanel = nil; self.overlay = nil
            if let canvas = self.conversationCanvas {
                canvas.window?.invalidateCursorRects(for: canvas)
                canvas.removeFromSuperview(); self.conversationCanvas = nil
                if NSCursor.current == .crosshair { NSCursor.arrow.set() }
            }
            if conversation != nil {
                self.conversationWindow = nil; self.save = nil
                Self.conversationEditors.remove(self)
                // Keep the monitor through Escape's key-up so a single press
                // cannot also dismiss the underlying conversation.
                if !self.annotationEscapeDown, let monitor = self.monitor {
                    NSEvent.removeMonitor(monitor); self.monitor = nil
                }
            }
            if returnFocus { DispatchQueue.main.async(execute: restore) }
            self.updateCommands()
        }
        if let popover, popover.isShown, returnFocus {
            closingPopover = popover
            finishAfterPopoverClose = finish
            popover.close()
        } else {
            popover?.delegate = nil
            popover?.close()
            finish()
        }
        updateCommands()
    }

    private func trace(_ event: String) {
        // Deliberately omit filenames, selected text and comments.
        lifecycleLog.info("\(event, privacy: .public); visible=\(self.panel?.isVisible == true) key=\(self.panel?.isKeyWindow == true) item=\(!self.items.isEmpty) annotation=\(self.pending != nil || self.closingPopover != nil)")
    }
}

/// Quick Look's web display asks with a modal alert whether to open a page that
/// submits a form, reloads or goes back. Quick Look can close and free the display
/// while that alert waits, and answering it then crashes the app. Skip the alert:
/// the display then ignores the navigation, as it does after Cancel. It already
/// gives page alert(), confirm() and prompt() no UI, so a preview stays put.
///
/// Beware: QLWeb2DisplayBundle and _warnAboutNoNavigation are private to macOS.
/// If an update renames them this silently does nothing and the crash can return;
/// testWebPreviewNavigationNeverRunsAModalAlert fails when they are gone.
enum QuickLookWebNavigation {
    /// The display bundle loads with the first web preview, on whichever thread.
    private static let watching: Void = {
        _ = NotificationCenter.default.addObserver(forName: Bundle.didLoadNotification, object: nil, queue: nil) { _ in
            replaceAlert()
        }
    }()

    static func install() {
        _ = watching
        replaceAlert()
    }

    private static func replaceAlert() {
        guard let display = NSClassFromString("QLWeb2DisplayBundle"),
              let alert = class_getInstanceMethod(display, NSSelectorFromString("_warnAboutNoNavigation")) else { return }
        let skip: @convention(block) (AnyObject) -> Void = { _ in }
        method_setImplementation(alert, imp_implementationWithBlock(skip))
    }
}

/// Native close notifications are observations, not requests to close again.
/// Kept independent of QL's rendering so real NSWindow lifecycle notifications
/// can be checked offscreen without substituting or subclassing QLPreviewPanel.
@MainActor final class PreviewWindowSession: NSObject {
    private weak var window: NSWindow?
    private var didEnd: (() -> Void)?

    init(window: NSWindow, didEnd: @escaping () -> Void) {
        self.window = window; self.didEnd = didEnd
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification, object: window)
    }

    /// Only an explicit app request may ask the native window to disappear.
    func close() {
        let window = window
        finish()
        window?.orderOut(nil)
    }

    func invalidate() {
        NotificationCenter.default.removeObserver(self)
        window = nil; didEnd = nil
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        finish()
    }

    private func finish() {
        let completion = didEnd
        invalidate()
        completion?()
    }
}
