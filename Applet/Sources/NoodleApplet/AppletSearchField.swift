// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI

/// A toolbar has its own hosting view, so focus is handed to the native field
/// when it joins the window rather than relying on the file pane's focus scope.
struct AppletSearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = ToolbarSearchTextField()
        field.placeholderString = "Search"
        field.stringValue = text
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search noodlets")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        if focused, let window = field.window, window.firstResponder !== field.currentEditor() {
            window.makeFirstResponder(field)
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context)
        -> NSSize?
    {
        // Center the native text and field editor together in the search capsule.
        NSSize(width: proposal.width ?? 120, height: nsView.intrinsicContentSize.height)
    }
    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        field.delegate = nil
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AppletSearchField
        init(_ parent: AppletSearchField) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.text = field.stringValue }
        }
        func controlTextDidBeginEditing(_ notification: Notification) { parent.focused = true }
        func controlTextDidEndEditing(_ notification: Notification) { parent.focused = false }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector)
            -> Bool
        {
            guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
            parent.onCancel()
            return true
        }
    }
}

/// Search in a toolbar: a button that opens into a field, ⌘F included, and Close Search or Escape folds it again.
struct AppletToolbarSearch: View {
    @Binding var text: String
    @State private var searching = false
    @State private var focused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if searching {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                    AppletSearchField(text: $text, focused: $focused) { close() }.frame(minWidth: 0)
                    Button { close() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                    }.help("Close Search")
                }
                .padding(.horizontal, 9)
                .frame(minWidth: 120, idealWidth: 240, maxWidth: 240)
                .frame(height: 34)
                .overlay(Capsule().strokeBorder(.primary.opacity(focused ? 0.4 : 0), lineWidth: 2))
                .buttonStyle(.borderless)
                .transition(.opacity)
            } else {
                Button { if searching { focused = true } else { searching = true } } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }.help("Search (⌘F)").keyboardShortcut("f", modifiers: .command)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: searching)
    }

    private func close() {
        searching = false
        focused = false
        text = ""
    }
}

private final class ToolbarSearchTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }
}
