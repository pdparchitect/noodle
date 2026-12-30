// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import Observation

/// The usage ledger the Usage window reads, fed by the runtime's `onUsage`.
@MainActor
@Observable
public final class UsageHistory {
    public private(set) var revision = 0
    /// Set before opening the window to show one bot.
    public var agentFilter: UUID?
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var ledger: UsageLedger?
    /// A connection of its own for the Usage window, whose reads run on another thread and can take a while on a long
    /// history; the ledger's lock would otherwise hold up recording, and WAL lets both go on at once.
    @ObservationIgnored private var reader: UsageLedger?
    @ObservationIgnored private(set) var queries = 0

    public init(url: URL) {
        self.url = url
        ledger = try? UsageLedger(url: url)
        reader = try? UsageLedger(url: url)
    }

    private func connection(_ cached: inout UsageLedger?) throws -> UsageLedger {
        if let cached { return cached }
        let opened = try UsageLedger(url: url)
        cached = opened
        return opened
    }

    public func record(_ sample: UsageSample) {
        guard (try? connection(&ledger).record(sample)) == true else { return }
        revision += 1
    }

    public func recorded(session: String) -> [String: UsageTotal] {
        (try? connection(&ledger).recorded(session: session)) ?? [:]
    }

    /// What one person's bots used after `start`, oldest first, as a Hub plan's token limit counts it.
    public func spending(owner: UUID, after start: Date) -> [UsageSpend] {
        (try? verifiedSpending(owner: owner, after: start)) ?? []
    }

    /// A plan deciding whether to run a bot must distinguish unavailable history from zero spending.
    public func verifiedSpending(owner: UUID, after start: Date) throws -> [UsageSpend] {
        try connection(&ledger).spending(owner: owner, after: start)
    }

    /// What one bot used after `start`, oldest first, as its spending budget counts it.
    public func spending(agent: UUID, after start: Date) -> [UsageSpend] {
        (try? connection(&ledger).spending(agent: agent, after: start)) ?? []
    }

    public func days(from start: Date, to end: Date, agentID: UUID?) -> [UsageDay] {
        queries += 1
        return (try? connection(&ledger).days(from: start, to: end, agentID: agentID)) ?? []
    }

    /// The same days, read off the main thread, for the Usage window.
    public func loadDays(from start: Date, to end: Date, agentID: UUID?) async -> [UsageDay] {
        queries += 1
        let reader = try? connection(&self.reader)
        return await Task.detached(priority: .userInitiated) {
            (try? reader?.days(from: start, to: end, agentID: agentID)) ?? []
        }.value
    }
}
