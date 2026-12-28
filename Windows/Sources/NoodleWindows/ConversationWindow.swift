// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WinSDK
import WinUI

/// A conversation in a window of its own, beside the main one, drawn again as its source changes. One per conversation.
@MainActor final class ConversationWindow {
    let id: String
    let window = Window()
    let pane: ConversationPane
    private let source: ChatSource
    /// After it closed, to forget it.
    var closed: (() -> Void)?
    /// A key pressed in it, for the app's shortcuts; says whether it was one.
    var onKey: ((Shortcuts.Key) -> Bool)?

    init(id: String, source: ChatSource, drafts: WindowDrafts) {
        self.id = id
        self.source = source
        pane = ConversationPane(source: source, drafts: drafts)
        window.systemBackdrop = MicaBackdrop()
        window.content = pane.root
        let editor: TextBox = Xaml.find(pane.root, "Composer")
        editor.loaded.addHandler { [weak self] sender, _ in
            MainActor.assumeIsolated {
                guard self?.isInFront == true else { return }
                _ = try? (sender as? TextBox)?.focus(.programmatic)
            }
        }
        MainWindow.setIcon(of: window)
        // Seen before the focused control takes the key, as in the main window.
        pane.root.previewKeyDown.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args, self.onKey?(Shortcuts.pressed(args.key.rawValue)) == true else { return }
                args.handled = true
            }
        }
        window.closed.addHandler { [weak self] _, _ in MainActor.assumeIsolated {
            self?.pane.savePosition()
            self?.pane.cancelReveal()
            self?.closed?()
        } }
        // Read while it is the window in front, as the main window's conversation is.
        window.activated.addHandler { [weak self, source] _, args in
            MainActor.assumeIsolated {
                guard let self, args?.windowActivationState != .deactivated else { return }
                source.markRead(self.id)
            }
        }
    }

    func refresh(_ chat: ShownChat?) {
        guard let chat else {
            window.title = "Noodle"
            pane.showProblem("Conversation unavailable", detail: "Check the conversation list for changes.")
            return
        }
        window.title = chat.title
        pane.show(chat)
        if isInFront { source.markRead(id) }
    }

    /// As on Mac, opening a floating conversation normally again also unpins its window.
    func activate(floating: Bool) {
        try? window.activate()
        guard let handle = MainWindow.handle(of: window) else { return }
        if IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
        // HWND_TOPMOST and HWND_NOTOPMOST are pointer macros in the Windows SDK.
        let position = HWND(bitPattern: floating ? -1 : -2)
        SetWindowPos(handle, position, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE))
        _ = try? (Xaml.find(pane.root, "Composer") as TextBox).focus(.programmatic)
    }

    func close() { try? window.close() }

    /// Whether this window is the one the person is using.
    var isInFront: Bool {
        guard let handle = MainWindow.handle(of: window) else { return false }
        return GetForegroundWindow() == handle
    }
}
