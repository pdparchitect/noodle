// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

public struct BotSharingSummary<Hub> {
    public let direct: Hub?
    public let count: Int

    public init?(_ hubs: [Hub], people: (Hub) -> Int) {
        guard !hubs.isEmpty else { return nil }
        direct = hubs.count == 1 ? hubs.first : nil
        count = hubs.reduce(0) { $0 + people($1) }
    }
}
