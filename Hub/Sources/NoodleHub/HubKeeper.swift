// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ServiceManagement

/// The login agent that opens the Hub again when macOS ends it; see HubKeeper.
enum HubKeeper {
    private static let agent = SMAppService.agent(plistName: "com.pdparchitect.noodle.hub.keeper.plist")

    /// It goes with Open at Login. One turned off in Login Items stays off.
    static func follow(opensAtLogin: Bool) {
        // Noodle Hub Dev is not added to the login items.
        #if !DEBUG
        do {
            switch agent.status {
            case .notRegistered, .notFound: if opensAtLogin { try agent.register() }
            default: if !opensAtLogin { try agent.unregister() }
            }
        } catch {
            NSLog("Noodle Hub could not change whether it opens again by itself: \(error.localizedDescription)")
        }
        #endif
    }
}
