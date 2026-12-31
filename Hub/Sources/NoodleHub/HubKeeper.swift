// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleLaunchChecks

/// Opens the Hub again when macOS ends it.
enum HubKeeper {
    private static let keeper = AppKeeper(plistName: "com.pdparchitect.noodle.hub.keeper.plist")

    /// It goes with Open at Login. One turned off in Login Items stays off.
    static func follow(opensAtLogin: Bool) {
        // Noodle Hub Dev is not added to the login items.
        #if !DEBUG
        do {
            try keeper.follow(opensAtLogin: opensAtLogin)
        } catch {
            NSLog("Noodle Hub could not change whether it opens again by itself: \(error.localizedDescription)")
        }
        #endif
    }
}
