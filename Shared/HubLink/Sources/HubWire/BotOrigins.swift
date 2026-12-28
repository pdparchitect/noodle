// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Where the bots offered for a group run, as the lists to add them from show it.
public enum BotOrigins {
    /// Each bot's place, but only once they run in more than one: bots that all run in one place need no label.
    public static func labels<ID: Hashable>(_ places: [ID: String]) -> [ID: String] {
        Set(places.values).count > 1 ? places : [:]
    }
}
