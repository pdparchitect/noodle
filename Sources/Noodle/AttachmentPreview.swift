// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import NoodleCore

typealias CompanionStore = NoodleStore

extension NoodleStore {
    func companions(in conversation: BotConversation) -> [ConversationAttachment] {
        ConversationAttachment.companions(newestFirst: messages(for: conversation).reversed().flatMap { attachments(for: $0) })
    }

    /// Whether `attachment` is a noodlet on a Noodle Hub, which can run on this Mac or there.
    func isHubNoodlet(_ attachment: ConversationAttachment) -> Bool {
        guard case .noodlet? = attachment.companion else { return false }
        return hubMirrors.contains { $0.owns(conversation: attachment.conversationID) }
    }

    /// Opens a link; a Hub's noodlet `at` the place the person asked for, if they did.
    func openCompanion(_ attachment: ConversationAttachment, at place: NoodletManifest.Placement? = nil) async throws {
        guard let link = attachment.companion, let url = attachment.url else { return }
        // On a Noodle Hub they run on the Hub's Mac, so their links open a live view instead.
        if let mirror = hubMirrors.first(where: { $0.owns(conversation: attachment.conversationID) }) {
            var target = HubSurfaceTarget(conversationID: attachment.conversationID, attachmentID: attachment.id,
                                          title: attachment.companionTitle)
            if case .noodlet = link { target.noodlet = true }
            if case .browser = link { target.browser = true }
            if case .computer(let computer, _, _) = link {
                surfacePanels.open(computer: computer, on: mirror, title: target.title, card: target, store: self)
            } else {
                surfacePanels.open(target, store: self, at: place)
            }
            return
        }
        switch link {
        case .browser: try await browsers.open(url)
        case .computer: try await computers.open(url)
        case .noodlet:
            try await noodletAnnotations.open(url, from: attachment.conversationID,
                                              region: KeyboardBindings.shared.binding(for: .annotateRegion),
                                              selection: KeyboardBindings.shared.binding(for: .annotateSelection))
        }
    }
}
