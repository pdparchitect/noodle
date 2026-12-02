import Foundation
import WinUI

/// A conversation in a window of its own, beside the main one, drawn again as its source changes. One per conversation.
@MainActor final class ConversationWindow {
    let id: String
    private let window = Window()
    let pane: ConversationPane
    /// After it closed, to forget it.
    var closed: (() -> Void)?

    init(id: String, source: ChatSource) {
        self.id = id
        pane = ConversationPane(source: source)
        window.systemBackdrop = MicaBackdrop()
        window.content = pane.root
        MainWindow.setIcon(of: window)
        window.closed.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.closed?() } }
    }

    func refresh(_ chat: ShownChat?) {
        guard let chat else { return }
        window.title = chat.title
        pane.show(chat)
    }

    func activate() { try? window.activate() }
}
