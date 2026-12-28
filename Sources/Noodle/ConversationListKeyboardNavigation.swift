// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI

/// Only the conversation list shortcuts forward Tab; text fields, menus and
/// modified keys keep their native handling.
struct ConversationListKeyboardNavigation: ViewModifier {
    let hasSelection: Bool
    /// The selected row's item, so its highlight is kept when the selection changes while the list is not focused.
    let selection: AnyHashable?
    let searchIsFocused: Bool
    let focusComposer: () -> Void
    var focusRequest: UUID? = nil
    @FocusState private var listIsFocused: Bool

    func body(content: Content) -> some View {
        content.focused($listIsFocused).onKeyPress(.tab, phases: .down) { press in
            guard hasSelection, !searchIsFocused,
                  press.modifiers.intersection([.shift, .option, .control, .command]).isEmpty else { return .ignored }
            focusComposer()
            return .handled
        }
        .onChange(of: focusRequest) { _, request in
            if request != nil { listIsFocused = true }
        }
        .background(SidebarSelectionEmphasis(listIsFocused: listIsFocused, selection: selection))
    }
}

/// Keeps the selected row in the accent once focus moves on, as it does to the message field after a click, where a
/// list would grey it; a window in the background still greys it. The list is AppKit's table underneath, which greys
/// its rows whenever it is not first responder, so the selected row is watched and set back each time.
private struct SidebarSelectionEmphasis: NSViewRepresentable {
    let listIsFocused: Bool
    let selection: AnyHashable?

    func makeNSView(context: Context) -> EmphasisView { EmphasisView() }

    func updateNSView(_ view: EmphasisView, context: Context) {
        // Once the list has drawn the new selection and AppKit has moved the first responder.
        Task { @MainActor in view.emphasize() }
    }

    final class EmphasisView: NSView {
        private weak var table: NSTableView?
        private var observers: [NSObjectProtocol] = []
        private var watched: [NSKeyValueObservation] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            // Coming back to the window greys the rows again, and scrolling makes new ones.
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.emphasize() }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let clip = note.object as? NSClipView, clip === self.findTable()?.enclosingScrollView?.contentView else { return }
                    self.emphasize()
                }
            })
            Task { @MainActor in self.emphasize() }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        func emphasize() {
            guard let window, let table = findTable() else { return }
            watched = []
            table.enumerateAvailableRowViews { row, _ in
                guard row.isSelected else { return }
                if window.isKeyWindow, !row.isEmphasized { row.isEmphasized = true }
                watched.append(row.observe(\.isEmphasized) { row, _ in
                    MainActor.assumeIsolated {
                        if !row.isEmphasized, row.isSelected, row.window?.isKeyWindow == true { row.isEmphasized = true }
                    }
                })
            }
        }

        /// The list's table: the first one under this view's nearest ancestor that holds one.
        private func findTable() -> NSTableView? {
            if let table { return table }
            var ancestor = superview
            while let view = ancestor {
                if let found = Self.firstTable(in: view) {
                    table = found
                    return found
                }
                ancestor = view.superview
            }
            return nil
        }

        private static func firstTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for subview in view.subviews {
                if let table = firstTable(in: subview) { return table }
            }
            return nil
        }
    }
}
