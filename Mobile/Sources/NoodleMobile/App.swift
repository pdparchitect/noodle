// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import Intents
import SwiftUI
import UIKit
import UserNotifications

@main
struct NoodleMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase
    @State private var floatingWindow = FloatingWindow()
    @State private var notifications = HubNotifications()
    @State private var hubs: HubMemberships
    /// The first Hub joined, until its welcome is done.
    @State private var welcoming: HubPairing?

    init() {
        AppAudio.rest()
        let shared = AppGroup.hubs ?? URL.applicationSupportDirectory.appendingPathComponent("Hubs", isDirectory: true)
        let memberships = HubMemberships(directory: shared, deviceName: UIDevice.current.name)
        _hubs = State(initialValue: memberships)
        // What each Hub last synced is read off the main thread from now, so it is ready by the time the list shows.
        for pairing in memberships.hubs { HubChats.preload(pairing) }
        // Pulling to refresh writes the wordmark instead of turning the spinner.
        UIRefreshControl.appearance().tintColor = .clear
    }

    var body: some Scene {
        WindowGroup {
            @Bindable var search = PhoneSearch.shared
            Group {
                if hubs.hubs.isEmpty {
                    JoinView()
                        .modifier(PhoneSearchSource(chats: [], ready: true) { _ in })
                } else if let welcoming {
                    HubWelcomeView(pairing: welcoming) { group in
                        if let group { delegate.opening = NotificationRoute(topic: PushTopic.topic(for: welcoming), conversation: group.id) }
                        self.welcoming = nil
                    }
                } else {
                    AgentsView(pairings: hubs.hubs, opening: Binding(get: { delegate.opening }, set: { delegate.opening = $0 }))
                }
            }
            .environment(hubs)
            .environment(floatingWindow)
            .alert("This item is no longer available.", isPresented: $search.unavailable) {
                Button("OK", role: .cancel) {}
            }
            // Only a phone with no other Hub is welcomed; the welcome makes the team only for someone with no bots there.
            .onChange(of: hubs.hubs.count) { before, after in
                if before == 0, after == 1 { welcoming = hubs.hubs.first }
                // With the last Hub left the list is gone, and with it what the widgets show.
                if after == 0 {
                    BotWidgetPublisher.shared.observer.clear()
                    Task { await AppBadge.show(0) }
                }
            }
            // A bot tapped in a widget opens like a tapped notification, and its call button calls the bot as well.
            // Any other link is an invitation, opened from Messages, Mail or a QR code in the Camera app.
            .onOpenURL { url in
                if let target = WidgetNoodlet.target(url) {
                    if let hub = hubs.hubs.first(where: { CurrentHub.space(of: $0) == target.hub }) {
                        delegate.opening = NotificationRoute(topic: PushTopic.topic(for: hub), conversation: target.id, noodlet: target.id)
                    }
                } else if let link = WidgetLink(url: url) {
                    AgentOpening.shared.link = link
                } else {
                    hubs.offer(url.absoluteString)
                }
            }
            // A conversation iOS suggested, as in Spotlight, opens like a tapped notification.
            .onContinueUserActivity(NSStringFromClass(INSendMessageIntent.self)) { activity in
                guard let key = ((activity.interaction?.intent as? INSendMessageIntent)?.conversationIdentifier)
                    .flatMap(ShareTarget.Key.init(identifier:)),
                      let pairing = hubs.hubs.first(where: { CurrentHub.name(of: $0) == key.hub }) else { return }
                delegate.opening = NotificationRoute(topic: PushTopic.topic(for: pairing), conversation: key.conversation)
            }
            .alert("Join this Hub?", isPresented: Binding(get: { hubs.offered != nil }, set: { if !$0 { hubs.declineOffered() } }),
                   presenting: hubs.offered) { invitation in
                Button("Cancel", role: .cancel) {}
                Button("Join") { Task { await hubs.join(invitation.url().absoluteString) } }
            } message: { invitation in
                Text("Hub key \(invitation.hubKey.fingerprint)")
            }
            .task { await hubs.stayConnected() }
            .onChange(of: phase, initial: true) { old, next in
                hubs.setForeground(next == .active)
                if next == .active { BotWidgetPublisher.shared.observer.foreground() }
                if next == .background { BotWidgetPublisher.shared.observer.flush() }
                if old == .background { for hub in hubs.hubs { hub.resume() } }
            }
            .task { await CallPushes.shared.keepGrants(hubs) }
            .task(id: NotificationKey(hubs: hubs.hubs.map(CurrentHub.name), active: phase == .active)) {
                guard phase == .active, let shelf = BotWidgetShelf.configured() else { return }
                await CallPushes.shared.keepWidgetAccess(hubs, shelf: shelf)
            }
            // Again each time the app comes back, since notifications may have been turned off or on in Settings.
            .task(id: NotificationKey(hubs: hubs.hubs.map(CurrentHub.name), active: phase == .active)) {
                guard phase == .active else { return }
                // Nobody is asked until there is a Hub to hear from.
                let allowed = hubs.hubs.isEmpty ? true : await HubNotifications.allowed(registering: delegate)
                if !hubs.hubs.isEmpty, Bundle.main.bundleIdentifier == CallPushEnvironment.servedBundleID {
                    if let token = delegate.token, allowed {
                        CallPushes.shared.alertToken = .token(token)
                    } else if await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied {
                        CallPushes.shared.alertToken = .notAllowed
                    }
                }
                await notifications.register(hubs.hubs, allowed: allowed)
            }
        }
        .commands { NoodleCommands() }
        WindowGroup("Noodlet", id: "noodlet", for: UUID.self) { $id in
            NoodletWindow(id: id, window: floatingWindow)
        }
        .handlesExternalEvents(matching: [])
    }
}

private struct NotificationKey: Equatable {
    let hubs: [String]
    let active: Bool
}

/// A joined Hub, named on the phone by its folder.
@MainActor enum CurrentHub {
    static func name(of pairing: HubPairing) -> String { pairing.directory.lastPathComponent }

    /// Its space, by the Hub's key, so the choice is kept when the Hub is left and joined again.
    static func space(of pairing: HubPairing) -> String { pairing.hub?.key.spaceKey ?? name(of: pairing) }

    /// A widget's bot on a Hub this phone is in; nil once the Hub is left.
    static func route(to link: WidgetLink, in pairings: [HubPairing]) -> NotificationRoute? {
        pairings.first { space(of: $0) == link.hub }
            .map { NotificationRoute(topic: PushTopic.topic(for: $0), conversation: link.conversationID, call: link.call, widgetRequest: link.request) }
    }
}
