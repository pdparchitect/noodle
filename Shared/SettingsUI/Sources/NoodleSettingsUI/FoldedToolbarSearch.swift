// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI

extension View {
    /// Keeps the toolbar's `searchable` field a button until it is used, as the system does by itself only
    /// when the toolbar is short of room; SwiftUI's own way to ask, `searchToolbarBehavior(.minimize)`, isn't on the Mac.
    public func foldsToolbarSearch() -> some View { background(ToolbarSearchFolder()) }
}

private struct ToolbarSearchFolder: NSViewRepresentable {
    func makeNSView(context: Context) -> FolderView { FolderView() }
    func updateNSView(_ view: FolderView, context: Context) {}

    final class FolderView: NSView {
        private static let limit = "FoldedToolbarSearch"

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            // SwiftUI adds the search item, and can replace it, on its own time.
            NotificationCenter.default.addObserver(self, selector: #selector(fold), name: NSWindow.didUpdateNotification, object: window)
        }

        @objc private func fold() {
            for case let item as NSSearchToolbarItem in window?.toolbar?.items ?? []
            where !item.searchField.constraints.contains(where: { $0.identifier == Self.limit }) {
                // Below required, so that the item can still open the field to the width it prefers.
                let limit = item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 36)
                limit.priority = .defaultHigh
                limit.identifier = Self.limit
                limit.isActive = true
            }
        }
    }
}
