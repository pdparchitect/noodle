// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import NoodleCore

/// A real scroll view keeps long drafts reachable with a trackpad even when the
/// editor isn't focused. SwiftUI retains ownership of the draft and outer styling.
struct ScrollableChatComposer: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let conversationID: UUID
    let placeholder: String
    let agents: [AgentRecord]
    let preferredIDs: Set<UUID>
    let separatesPreferredAgents: Bool
    var people: [String] = []
    let completion: ComposerNameCompletion
    let submit: () -> Void
    var submitImmediately: (() -> Void)? = nil
    var focusSidebar: (() -> Void)? = nil
    var pasteAttachments: ((NSPasteboard) -> Bool)? = nil
    /// Paste as Attachment: text becomes a file however short it is.
    var forcePasteAttachments: ((NSPasteboard) -> Bool)? = nil
    var dropFiles: (([URL]) -> Void)? = nil
    @AppStorage(ComposerNameCompletion.descriptionsDefaultsKey) private var showDescriptions = true
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> ComposerScrollView {
        let view = ComposerScrollView()
        view.editor.delegate = context.coordinator
        context.coordinator.view = view
        view.focusChanged = { [weak coordinator = context.coordinator] focused in
            coordinator?.focusChanged(focused)
        }
        return view
    }

    func updateNSView(_ view: ComposerScrollView, context: Context) {
        context.coordinator.parent = self
        view.editor.isEditable = isEnabled
        view.editor.submitImmediately = isEnabled ? submitImmediately : nil
        view.editor.pasteAttachments = isEnabled ? pasteAttachments : nil
        view.editor.forcePasteAttachments = isEnabled ? forcePasteAttachments : nil
        view.editor.dropFiles = isEnabled ? dropFiles : nil
        let requestFocus = isFocused && !context.coordinator.lastRequestedFocus
        context.coordinator.lastRequestedFocus = isFocused
        let focusRevision = context.coordinator.focusRevision
        if view.editor.placeholder != placeholder {
            view.editor.placeholder = placeholder
            view.editor.setAccessibilityLabel(placeholder)
        }
        var replacedText = false
        if context.coordinator.conversationID != conversationID {
            completion.detach()
            context.coordinator.conversationID = conversationID
            view.editor.undoManager?.removeAllActions()
            view.editor.string = text
            replacedText = true
            view.editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            view.editor.scrollRangeToVisible(view.editor.selectedRange())
        } else if view.editor.string != text, !view.editor.hasMarkedText() {
            // A send or an edit in another window replaces this editor's history.
            view.editor.undoManager?.removeAllActions()
            view.editor.string = text
            replacedText = true
            view.editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            view.editor.scrollRangeToVisible(view.editor.selectedRange())
        }
        if replacedText { view.invalidateIntrinsicContentSize() }
        DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
            guard let view, let coordinator else { return }
            if requestFocus, coordinator.focusRevision == focusRevision,
               coordinator.parent.isFocused, view.window?.firstResponder !== view.editor {
                view.window?.makeFirstResponder(view.editor)
            }
            coordinator.attachCompletion()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ComposerScrollView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? 300)
        return CGSize(width: width, height: nsView.fittingHeight(width: width))
    }

    static func dismantleNSView(_ view: ComposerScrollView, coordinator: Coordinator) {
        coordinator.parent.completion.detach()
        view.focusChanged = nil
        view.editor.delegate = nil
        view.editor.submitImmediately = nil
        view.editor.pasteAttachments = nil
        view.editor.forcePasteAttachments = nil
        view.editor.dropFiles = nil
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ScrollableChatComposer
        var conversationID: UUID?
        var lastRequestedFocus = false
        var focusRevision = 0
        weak var view: ComposerScrollView?
        init(_ parent: ScrollableChatComposer) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.editor.string
            view.editor.needsDisplay = true
            view.invalidateIntrinsicContentSize()
            view.editor.scrollRangeToVisible(view.editor.selectedRange())
        }

        func focusChanged(_ focused: Bool) {
            focusRevision += 1
            let revision = focusRevision
            // Do not mutate SwiftUI state during its own AppKit update pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.focusRevision == revision,
                      let view = self.view, (view.window?.firstResponder === view.editor) == focused else { return }
                if self.parent.isFocused != focused { self.parent.isFocused = focused }
                if focused { self.attachCompletion() } else { self.parent.completion.detach() }
            }
        }

        func attachCompletion() {
            guard let view, view.window?.firstResponder === view.editor else { return }
            parent.completion.attach(to: view.editor, anchor: view, agents: parent.agents,
                preferredIDs: parent.preferredIDs, separatesPreferredAgents: parent.separatesPreferredAgents,
                people: parent.people, showDescriptions: parent.showDescriptions)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags.intersection([.shift, .option, .control, .command]) ?? []
            if commandSelector == #selector(NSResponder.insertBacktab(_:)),
               modifiers.intersection([.option, .control, .command]).isEmpty,
               let focusSidebar = parent.focusSidebar {
                parent.completion.detach()
                parent.isFocused = false
                focusSidebar()
                return true
            }
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if modifiers.contains(.shift) || modifiers.contains(.option) { return false }
            parent.submit()
            return true
        }
    }
}

@MainActor final class ComposerScrollView: NSScrollView {
    let editor = ComposerTextView(frame: .zero)
    var focusChanged: ((Bool) -> Void)?
    private let composerFont = NSFont.systemFont(ofSize: 14)
    private let measurementLayout = NSLayoutManager()
    private let measurementContainer = NSTextContainer(size: .zero)

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .automatic
        editor.isRichText = false
        editor.importsGraphics = false
        // Keep the system's floating Siri/Writing Tools control off the composer.
        editor.writingToolsBehavior = .none
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = composerFont
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.isContinuousSpellCheckingEnabled = true
        editor.isGrammarCheckingEnabled = true
        editor.isAutomaticSpellingCorrectionEnabled = true
        documentView = editor
        editor.registerForDraggedTypes([.fileURL])
        editor.focusChanged = { [weak self] in self?.focusChanged?($0) }

        // SwiftUI probes several widths while sizing nested stacks. Measuring
        // the live container reflows the editor at those speculative widths and
        // changes its scroll position. Share the text, but keep layout separate.
        measurementContainer.lineFragmentPadding = 0
        measurementContainer.maximumNumberOfLines = 6
        measurementLayout.addTextContainer(measurementContainer)
        editor.textStorage?.addLayoutManager(measurementLayout)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func fittingHeight(width: CGFloat) -> CGFloat {
        let size = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
        if measurementContainer.containerSize != size { measurementContainer.containerSize = size }
        measurementLayout.ensureLayout(for: measurementContainer)
        let line = ceil(measurementLayout.defaultLineHeight(for: composerFont))
        // The extra fragment overlaps the used rect for an empty editor. Adding
        // their heights counts that line twice and shifts the transcript as the
        // first character is entered. Measure their union's bottom instead.
        let used = ceil(max(measurementLayout.usedRect(for: measurementContainer).maxY,
                            measurementLayout.extraLineFragmentRect.maxY))
        return min(line * 6, max(line, used))
    }
}

@MainActor final class ComposerTextView: NSTextView {
    var submitImmediately: (() -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var pasteAttachments: ((NSPasteboard) -> Bool)?
    var forcePasteAttachments: ((NSPasteboard) -> Bool)?
    var dropFiles: (([URL]) -> Void)?
    var placeholder = "" { didSet { needsDisplay = true } }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + super.acceptableDragTypes.filter { $0 != .fileURL }
    }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        // Image data alone, as Preview copies a selection, would otherwise leave
        // Paste disabled before the conversation gets to attach it.
        [.fileURL] + super.readablePasteboardTypes.filter { $0 != .fileURL }
            + (pasteAttachments == nil ? [] : [.png, .tiff])
    }
    override func dragOperation(for draggingInfo: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        if dropFiles != nil, draggingInfo.draggingPasteboard.canReadObject(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) {
            return draggingInfo.draggingSourceOperationMask.intersection(.copy)
        }
        return super.dragOperation(for: draggingInfo, type: type)
    }
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        // Covers Paste and Match Style and text dragged into the editor, too.
        if pasteAttachments?(pasteboard) == true { return true }
        // NSTextView otherwise consumes text documents itself, inserting their
        // contents or path instead of letting the conversation attach the file.
        if let dropFiles,
           let urls = pasteboard.readObjects(forClasses: [NSURL.self],
               options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            dropFiles(urls)
            return true
        }
        return super.readSelection(from: pasteboard, type: type)
    }
    override func paste(_ sender: Any?) {
        if pasteAttachments?(.general) == true { return }
        pasteAsPlainText(sender)
    }
    /// Sent by Edit > Paste as Attachment and the editor's context menu.
    @objc func pasteAsAttachment(_ sender: Any?) {
        if !pasteAsAttachment(from: .general) { NSSound.beep() }
    }
    func pasteAsAttachment(from pasteboard: NSPasteboard) -> Bool {
        forcePasteAttachments?(pasteboard) == true
    }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(pasteAsAttachment(_:)) { return isEditable && forcePasteAttachments != nil }
        return super.validateUserInterfaceItem(item)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if let menu, forcePasteAttachments != nil,
           let paste = menu.items.firstIndex(where: { $0.action == #selector(paste(_:)) }) {
            menu.insertItem(NSMenuItem(title: "Paste as Attachment", action: #selector(pasteAsAttachment(_:)),
                                       keyEquivalent: ""), at: paste + 1)
        }
        return menu
    }
    private func handleImmediateSend(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard window?.firstResponder === self, !hasMarkedText(), let submitImmediately,
              modifiers == .command || modifiers == .control,
              event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}" else { return false }
        if !event.isARepeat { submitImmediately() }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleImmediateSend(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if handleImmediateSend(event) { return }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.charactersIgnoringModifiers?.lowercased() == "v", modifiers == .control,
           pasteAttachments?(.general) == true { return }
        super.keyDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged?(true) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged?(false) }
        return accepted
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        (placeholder as NSString).draw(at: .zero, withAttributes: [
            .font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.placeholderTextColor
        ])
    }
}
