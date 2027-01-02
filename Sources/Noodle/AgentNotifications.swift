// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Foundation
import HubLink
import NoodleCore
import NoodleRuntime
import ProductIdentity
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// Notification Center banners for bots' replies, sign-ins, pauses and calls, in every app. The app sets how its
/// bots look, the sound a reply makes and where pictures are kept, and routes clicks with `click(in:)`.
@MainActor enum AgentNotifications {
    static let conversationIDKey = "conversationID"
    static let messageIDKey = "messageID"
    static let signInKey = "signIn"
    static let callKey = "call"
    static let alertKey = "alert"
    nonisolated static let approvalKey = "approval"
    nonisolated static let agentKey = "agent"
    /// A held call's banner offers its decision; either needs the Mac unlocked.
    static let approvalCategory = "approval"
    /// A call the notification cannot show in full has no Approve: a click opens it to read.
    static let longApprovalCategory = "approval-long"
    nonisolated static let approveAction = "approve", declineAction = "decline"
    /// One at a time: a call rings again by replacing it.
    private static let ringingIdentifier = "ringing"

    /// The bot's picture beside a banner, drawn at 128 points.
    static var picture: (AgentRecord) -> AnyView = { _ in AnyView(EmptyView()) }
    /// The sound of a reply's banner.
    static var replySound: () -> UNNotificationSound? = { .default }
    /// Called once the person answered the authorization request, as when a badge may now show.
    static var onAuthorized: () -> Void = {}
    /// Where the pictures are written for Notification Center, under the app's Caches.
    static var picturesFolder = ["NotificationPictures"]

    private static let logger = ProductLog(.app, .notifications)

    /// While the app is in front with a window open, its sidebar and conversations show what arrived.
    static var shouldPresentActivity: Bool {
        let hasVisibleWindow = NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized }
        return !NSApp.isActive || !hasVisibleWindow
    }

    static func configure(delegate: any UNUserNotificationCenterDelegate) {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        let decline = UNNotificationAction(identifier: declineAction, title: "Decline", options: [.authenticationRequired])
        center.setNotificationCategories([UNNotificationCategory(identifier: approvalCategory, actions: [
            UNNotificationAction(identifier: approveAction, title: "Approve", options: [.authenticationRequired]), decline,
        ], intentIdentifiers: []), UNNotificationCategory(identifier: longApprovalCategory, actions: [decline], intentIdentifiers: [])])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, error in
            if let error {
                logger.error("Notification authorization failed: \(error.localizedDescription)")
            }
            // The saved unread count may have been applied before badges were authorized.
            Task { @MainActor in onAuthorized() }
        }
    }

    static func content(message: ChatMessage, from agent: AgentRecord, in conversation: BotConversation) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = agent.displayName
        if conversation.kind == .group {
            content.subtitle = conversation.displayName
        }
        content.body = MessageSegment.notificationText(message.body)
        content.userInfo = [conversationIDKey: conversation.id.uuidString, messageIDKey: message.id.uuidString]
        return content
    }

    /// Posts the bots' replies among `messages`, those that notify, once the reply sound has had its say: the person's
    /// own messages and the app's notices never post.
    static func post(replies messages: [ChatMessage], agent: (UUID) -> AgentRecord?, conversation: (UUID) -> BotConversation?) {
        guard !messages.isEmpty, MessageReceivedSound.announce(newMessages: messages.count) else { return }
        for message in messages {
            guard case .agent(let id) = message.author, let agent = agent(id),
                  let conversation = conversation(message.conversationID) else { continue }
            post(message: message, from: agent, in: conversation)
        }
    }

    static func post(message: ChatMessage, from agent: AgentRecord, in conversation: BotConversation) {
        guard shouldPresentActivity else { return }
        let content = content(message: message, from: agent, in: conversation)
        content.sound = replySound()
        add(content, identifier: message.id.uuidString, agent: agent, pictureName: message.id.uuidString)
    }

    /// Rings for a call a bot placed. It is time-sensitive, so it rings through a Focus that lets the app's
    /// time-sensitive notifications through, and Focus and Do Not Disturb silence it otherwise. The panel shows who calls.
    static func ring(_ call: AgentCallRequest, from agent: AgentRecord) {
        let content = UNMutableNotificationContent()
        content.title = agent.displayName
        content.body = MessageSegment.notificationText(call.reason)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = [conversationIDKey: call.conversationID.uuidString, callKey: call.id.uuidString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: ringingIdentifier, content: content, trigger: nil))
    }

    static func stopRinging() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [ringingIdentifier])
    }

    /// Takes back the replies shown from a conversation, as when its group is muted.
    static func withdraw(conversation id: UUID) {
        Task {
            let center = UNUserNotificationCenter.current()
            let shown = await center.deliveredNotifications().filter {
                $0.request.content.userInfo[conversationIDKey] as? String == id.uuidString
                    && $0.request.content.userInfo[messageIDKey] != nil
            }
            center.removeDeliveredNotifications(withIdentifiers: shown.map(\.request.identifier))
        }
    }

    /// Shown even while the app is in front: the bot waits until the person signs in. It opens the bot's
    /// conversation, whose Sign In… signs its login in.
    static func postSignInRequired(for agent: AgentRecord, conversationID: UUID?) {
        let harness = HarnessProvider(rawValue: agent.harnessIdentifier ?? "")?.displayName ?? "The harness"
        let content = UNMutableNotificationContent()
        content.title = agent.displayName
        content.body = "\(harness) needs you to sign in again."
        content.sound = .default
        content.userInfo = [signInKey: true]
        if let conversationID { content.userInfo[conversationIDKey] = conversationID.uuidString }
        // One per bot: a later expiry replaces the earlier banner.
        add(content, identifier: "sign-in-\(agent.id.uuidString)", agent: agent, pictureName: UUID().uuidString)
    }

    /// Only while the app is in the background: in front, the sidebar and the conversation show it.
    static func postPaused(_ agent: AgentRecord, summary: String, detail: String, conversationID: UUID?) {
        guard shouldPresentActivity else { return }
        let content = UNMutableNotificationContent()
        content.title = agent.displayName
        content.subtitle = summary
        content.body = detail
        content.sound = .default
        if let conversationID { content.userInfo = [conversationIDKey: conversationID.uuidString] }
        // One per bot: a later pause replaces the earlier banner.
        add(content, identifier: "paused-\(agent.id.uuidString)", agent: agent, pictureName: UUID().uuidString)
    }

    /// Something a bot did that the person must hear of even with the app in front, such as a conversation it started;
    /// a click opens that conversation. It is time-sensitive, so a Focus that allows those lets it through.
    static func postAlert(from agent: AgentRecord, subtitle: String, body: String, conversationID: UUID) {
        add(alertContent(from: agent, subtitle: subtitle, body: body, conversationID: conversationID),
            identifier: "alert-\(conversationID.uuidString)", agent: agent, pictureName: UUID().uuidString)
    }

    static func alertContent(from agent: AgentRecord, subtitle: String, body: String, conversationID: UUID) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = agent.displayName
        content.subtitle = subtitle
        content.body = MessageSegment.notificationText(body)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = [conversationIDKey: conversationID.uuidString, alertKey: true]
        return content
    }

    /// A call a bot is waiting on the person to approve. It shows even with the app in front, and is time-sensitive, as
    /// the bot cannot go on until someone decides; it is taken back once decided.
    static func postApproval(_ approval: AgentApproval, from agent: AgentRecord) {
        let content = UNMutableNotificationContent()
        content.title = agent.displayName
        let notice = approval.notice(from: agent.displayName)
        // A phone opens a notification up before its buttons show; here Approve is there beside what a banner shows.
        let canApprove = notice.canApprove && showsWhole(notice.call)
        content.body = canApprove ? notice.text : notice.openText
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = canApprove ? approvalCategory : longApprovalCategory
        var info: [String: Any] = [approvalKey: approval.id.uuidString, agentKey: agent.id.uuidString]
        if let conversation = approval.conversationID { info[conversationIDKey] = conversation.uuidString }
        content.userInfo = info
        add(content, identifier: "approval-\(approval.id.uuidString)", agent: agent, pictureName: UUID().uuidString)
    }

    /// Whether a banner shows all of the text, under its title and beside a picture. It has four lines and never more, with
    /// Approve in its Options, and with the pointer on it that button covers the end of the last two: hence this width. The
    /// system's text size does not change it.
    static func showsWhole(_ text: String) -> Bool {
        let font = NSFont.systemFont(ofSize: 13), options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        func height(_ text: String) -> CGFloat {
            (text as NSString).boundingRect(with: CGSize(width: 175, height: CGFloat.greatestFiniteMagnitude), options: options, attributes: [.font: font]).height
        }
        return height(text) <= height("\n\n\n ") + 1
    }

    static func withdrawApproval(_ id: UUID) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval-\(id.uuidString)"])
    }

    /// How a banner shows while the app is in front: a ringing call only rings, since its panel shows who calls; a
    /// sign-in or an alert always shows; anything else only while the app is away.
    static func presentation(of notification: UNNotification) -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        if info[callKey] != nil { return [.sound] }
        return info[signInKey] != nil || info[alertKey] != nil || info[approvalKey] != nil || shouldPresentActivity ? [.banner, .sound] : []
    }

    /// What a clicked banner is about.
    struct Click {
        let conversationID: UUID?
        let messageID: UUID?
        /// A held call's banner: which call of which bot, and the decision when one of its buttons was chosen.
        var approval: (id: UUID, agent: UUID)? = nil
        var approve: Bool? = nil
    }

    nonisolated static func click(in response: UNNotificationResponse) -> Click {
        let info = response.notification.request.content.userInfo
        var click = Click(conversationID: (info[conversationIDKey] as? String).flatMap { UUID(uuidString: $0) },
                          messageID: (info[messageIDKey] as? String).flatMap { UUID(uuidString: $0) })
        if let id = (info[approvalKey] as? String).flatMap({ UUID(uuidString: $0) }), let agent = (info[agentKey] as? String).flatMap({ UUID(uuidString: $0) }) {
            click.approval = (id, agent)
            click.approve = response.actionIdentifier == approveAction ? true : response.actionIdentifier == declineAction ? false : nil
        }
        return click
    }

    private static func add(_ content: UNMutableNotificationContent, identifier: String, agent: AgentRecord, pictureName: String) {
        if let attachment = pictureAttachment(for: agent, name: pictureName) { content.attachments = [attachment] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
            if let error { logger.error("Unable to deliver notification: \(error.localizedDescription)") }
        }
    }

    private static func pictureAttachment(for agent: AgentRecord, name: String) -> UNNotificationAttachment? {
        let renderer = ImageRenderer(content: picture(agent).padding(8).environment(\.displayScale, 2))
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            logger.error("Unable to render the notification picture for \(agent.displayName, privacy: .public)")
            return nil
        }
        do {
            var directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            for component in picturesFolder { directory.appendPathComponent(component, isDirectory: true) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("\(name.lowercased()).png")
            try png.write(to: file, options: .atomic)
            return try UNNotificationAttachment(identifier: "bot-avatar", url: file,
                                                options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier])
        } catch {
            logger.error("Unable to attach the bot's picture: \(error.localizedDescription)")
            return nil
        }
    }
}
