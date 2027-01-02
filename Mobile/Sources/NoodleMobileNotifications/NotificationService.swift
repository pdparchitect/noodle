// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Intents
import UserNotifications

/// Turns a Hub's word of unread replies into a notification that names the bot and shows what it
/// said, fetched from the Hub itself. Nothing but the topic and the conversation passes through Apple.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()
    /// Delivered once: with the reply, or as it came when time runs out.
    private var pending: (content: UNMutableNotificationContent, deliver: (UNNotificationContent) -> Void)?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return contentHandler(request.content) }
        guard let hubs = AppGroup.hubs else { return contentHandler(content) }
        let payload = ReplyAlerts.payload(request.content.userInfo), route = PushTopic.route(userInfo: request.content.userInfo)
        guard payload != nil || route != nil else { return contentHandler(content) }
        lock.withLock { pending = (content, contentHandler) }
        if let payload { receive(payload, hubs: hubs) } else if let route { show(route, hubs: hubs) }
    }

    private func edit(_ change: (UNMutableNotificationContent) -> Void) {
        lock.withLock { if let pending { change(pending.content) } }
    }

    /// An alert of a Noodle Server, opened with the key the phone gave it, then shown as one that came through iCloud. One
    /// that does not open keeps the words it came with.
    private func receive(_ payload: PushAlertPayload, hubs: URL) {
        Task { @MainActor in
            guard let hub = ReplyAlerts.hub(of: payload, among: PushedHub.all(in: hubs)) else {
                // From a Hub the phone left: Noodle Push may have forgotten, so it hears again.
                await PushNotes.send(about: payload.hub, in: hubs)
                return self.finish(with: nil, from: nil)
            }
            // Turned off for this Hub, which has not heard or does not listen. iOS lets no alert be dropped, only quieted.
            guard ReplyAlerts.isOn(in: hub.folder) else {
                self.edit {
                    $0.sound = nil
                    $0.interruptionLevel = .passive
                }
                return self.finish(with: nil, from: nil)
            }
            guard let alert = ReplyAlerts.open(payload, from: hub) else { return self.finish(with: nil, from: nil) }
            // A tap finds the conversation by these, as it does for one from iCloud.
            let route = NotificationRoute(topic: PushTopic.topic(for: hub.folder), conversation: alert.conversationID)
            self.edit {
                $0.userInfo[LinkPush.topicField] = route.topic
                $0.userInfo[LinkPush.conversationField] = route.conversation.uuidString
            }
            switch alert.kind {
            case .reply, .held: self.show(route, hubs: hubs, alert: alert)
            case .signIn:
                let words = await HeldCallNotification.signIn(for: route, hubs: hubs)
                self.edit {
                    $0.threadIdentifier = route.conversation.uuidString
                    if let words { ($0.title, $0.body) = words }
                }
                self.finish(with: nil, from: nil)
            case nil: self.finish(with: nil, from: nil)
            }
        }
    }

    /// An `alert` says whether it is a reply and which, or a held call, where iCloud leaves that to be asked of the Hub.
    private func show(_ route: NotificationRoute, hubs: URL, alert: LinkAlert? = nil) {
        // A held call is no conversation that waits unread.
        let count = alert?.kind == .held ? nil : AppBadge.arrived(route, hubs: hubs)
        edit {
            // One stack per conversation in Notification Center.
            $0.threadIdentifier = route.conversation.uuidString
            // The icon counts the conversation too, with those already waiting on every Hub.
            if let count { $0.badge = NSNumber(value: count) }
        }
        Task { @MainActor in
            // The Hub pings a call a bot holds under the call's own ID: it shows as that call, with Approve and Decline.
            if alert?.kind != .reply, let held = await HeldCallNotification.held(for: route, hubs: hubs) {
                // The Mac and a Hub can both ping one question: the second takes the first's place, without a sound.
                if let directory = PushTopic.directory(of: route.topic, in: hubs),
                   AppBadge.pendingApprovals(besides: directory).contains(route.conversation) {
                    await HeldCallNotification.remove([route.conversation])
                    held.sound = nil
                    held.interruptionLevel = .passive
                }
                return self.finish(holding: held, route: route, hubs: hubs)
            }
            // Answered meanwhile, or its Hub is out of reach: the words it came with stay.
            if alert?.kind == .held { return self.finish(with: nil, from: nil) }
            let reply = await ReplyNotification.content(for: route, messageID: alert?.messageID, hubs: hubs)
            // As a message from the bot, with its picture, which also has the share sheet suggest the conversation.
            var intent: INSendMessageIntent?
            if let reply, let sender = reply.sender {
                let message = ConversationSuggestions.intent(from: sender, in: reply.target, saying: reply.text)
                await ConversationSuggestions.donate(message, .incoming, of: reply.target)
                intent = message
            }
            self.finish(with: reply, from: intent)
        }
    }

    /// A held call counts on the icon as one, not as an unread conversation.
    @MainActor private func finish(holding content: UNMutableNotificationContent, route: NotificationRoute, hubs: URL) {
        if let directory = PushTopic.directory(of: route.topic, in: hubs) {
            AppBadge.read(route.conversation, in: directory)
            AppBadge.setPendingApprovals(AppBadge.pendingApprovals(in: directory).union([route.conversation]), in: directory)
            content.badge = NSNumber(value: AppBadge.count(hubs: hubs))
        }
        lock.withLock {
            guard let pending else { return }
            self.pending = nil
            pending.deliver(content)
        }
    }

    /// Out of time, the notification shows as it came: "New reply".
    override func serviceExtensionTimeWillExpire() { finish(with: nil, from: nil) }

    private func finish(with reply: ReplyNotification.Content?, from intent: INSendMessageIntent?) {
        lock.withLock {
            guard let pending else { return }
            self.pending = nil
            if let reply {
                pending.content.title = reply.title
                pending.content.body = reply.body
            }
            // iOS names the bot and the group itself.
            if let reply, let intent, let message = pending.content.mutableCopy() as? UNMutableNotificationContent {
                message.body = reply.text
                if let updated = try? message.updating(from: intent) { return pending.deliver(updated) }
            }
            pending.deliver(pending.content)
        }
    }
}
