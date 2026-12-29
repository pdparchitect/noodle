// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI

/// The system's search field, for sheets, popovers and panels. In a toolbar or a sidebar use `searchable`.
public struct SearchField: NSViewRepresentable {
    private let prompt: String
    @Binding private var text: String
    private let takesFocus: Bool

    public init(_ prompt: String = "Search", text: Binding<String>, takesFocus: Bool = false) {
        self.prompt = prompt
        _text = text
        self.takesFocus = takesFocus
    }

    public func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    public func makeNSView(context: Context) -> NSSearchField {
        let field = FocusingSearchField()
        field.takesFocus = takesFocus
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.search)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    public func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.isEnabled = context.environment.isEnabled
        field.controlSize = context.environment.controlSize == .small ? .small : .regular
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor public final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        public func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
        /// The clear button reports only this when the cursor is elsewhere.
        @objc func search(_ field: NSSearchField) { text.wrappedValue = field.stringValue }
    }
}

private final class FocusingSearchField: NSSearchField {
    var takesFocus = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard takesFocus, window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) }
    }
}
