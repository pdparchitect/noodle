// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Foundation
import OSLog
import NoodleCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import NoodleRuntimeSettings
import HubLink

extension AgentNotifications {
    /// Noodle's look and sound: the bot's picture, the reply sound chosen in Settings, and its own pictures folder.
    @MainActor static func configureForNoodle(delegate: any UNUserNotificationCenterDelegate) {
        picture = { AnyView(BotAvatar(agent: $0, size: 128)) }
        replySound = { MessageReceivedSound.notificationSound() }
        onAuthorized = {
            NoodleStore.active?.updateDockBadge()
            // Before this a warning would go nowhere.
            LowDiskWatch.start()
        }
        picturesFolder = ["Noodle", "NotificationAvatars"]
        configure(delegate: delegate)
    }
}

/// How a message revealed from elsewhere, such as from a task, stands out in its conversation.
enum TranscriptHighlight {
    static let duration = Duration.seconds(2)
    static let opacity = 0.16
}

extension NoodleStore {
    /// Shows a message in its conversation: a transcript mounted later restores the place, and one already on
    /// screen scrolls to it. The latest message is the bottom, which keeps following new replies. `highlights` tints
    /// the message for a moment, so it stands out among those around it.
    func revealMessage(_ messageID: UUID, in conversationID: UUID, highlights: Bool = false) {
        guard let conversation = conversations.first(where: { $0.id == conversationID }),
              let viewport = TranscriptViewport.revealing(messageID, in: messages(for: conversation)) else { return }
        saveTranscriptViewport(viewport, for: conversationID)
        NotificationCenter.default.post(name: .revealTranscriptMessage, object: messageID)
        if highlights { highlight(messageID) }
    }

    /// Tints a message for `TranscriptHighlight.duration`, then fades it back.
    private func highlight(_ messageID: UUID) {
        highlightedMessageID = messageID
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: TranscriptHighlight.duration)
            guard let self, highlightedMessageID == messageID else { return }
            withAnimation(.easeOut(duration: 0.6)) { highlightedMessageID = nil }
        }
    }

    /// Lands on the notified message, in whichever window shows its conversation; `highlights` as `revealMessage`.
    func openNotification(conversationID: UUID, messageID: UUID?, highlights: Bool = false) {
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else { return }
        if let messageID { revealMessage(messageID, in: conversationID, highlights: highlights) }
        guard !conversationWindows.focus(conversationID) else { return }
        // Also covers a closed main window and a launch from the notification, before any window exists.
        selectedConversationID = conversationID
        conversationWindows.showMainWindow()
    }
}

