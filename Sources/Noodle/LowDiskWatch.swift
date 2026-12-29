// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import UserNotifications

/// Warns the person when this Mac's disk is nearly full, before macOS closes Noodle and other apps to make room.
@MainActor enum LowDiskWatch {
    private static let identifier = "low-disk"
    private static var timer: Timer?

    static func start() {
        guard timer == nil else { return }
        look()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in MainActor.assumeIsolated { look() } }
    }

    private static func look() {
        // What is free as it stands: macOS starts making room by this, not by what it could clear.
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey])
        guard let free = values?.volumeAvailableCapacity.map(Int64.init), LowDiskWarning().isDue(free: free) else { return }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content(free: free), trigger: nil))
    }

    static func content(free: Int64) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Your Mac is low on disk space"
        content.body = "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free. macOS may close Noodle and other apps to make room."
        content.sound = .default
        // Shown with Noodle in front too.
        content.userInfo = [AgentNotifications.alertKey: true]
        return content
    }
}
