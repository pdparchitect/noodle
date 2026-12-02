import Foundation
import ProductIdentity
import WinAppSDK

/// Windows notifications for replies while Noodle runs, and the unread count on its taskbar button, through the
/// Windows App SDK, which an app without a package may use once it registers. Where Windows refuses, the app goes on
/// without them.
@MainActor final class Notifier {
    /// Called with the conversation a clicked notification was about.
    var opened: ((String) -> Void)?
    private var isRegistered = false
    private static let log = ProductLog(.app, .notifications)

    init() {
        let manager = AppNotificationManager.default!
        // Windows calls back on a thread of its own.
        manager.notificationInvoked.addHandler { [weak self] _, args in
            guard let chat = try? args?.arguments?.lookup("chat") else { return }
            Task { @MainActor in self?.opened?(chat) }
        }
        do {
            // Named, as an app without a package has nothing else Windows could show its notifications under.
            try manager.register("Noodle", nil)
            isRegistered = true
        } catch {
            Self.log.warning("Notifications are off: \(String(describing: error), privacy: .public)")
        }
    }

    func post(_ reply: Reply) {
        guard isRegistered else { return }
        let author = reply.author == reply.title ? reply.title : "\(reply.author) in \(reply.title)"
        do {
            let notification = try AppNotificationBuilder()
                .addArgument("chat", reply.chat)
                .addText(author)
                .addText(String(reply.body.prefix(300)))
                .buildNotification()
            try AppNotificationManager.default.show(notification)
        } catch {
            Self.log.warning("A notification did not show: \(String(describing: error), privacy: .public)")
        }
    }

    /// The number on the taskbar button; none at zero.
    func setBadge(_ count: Int) {
        guard let badges = BadgeNotificationManager.current else { return }
        if count > 0 { try? badges.setBadgeAsCount(UInt32(count)) } else { try? badges.clearBadge() }
    }
}
