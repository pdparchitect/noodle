// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// One Hub for the lifetime of the app. Observe real stream failures and successes,
/// never a deliberate cancellation (for instance, when the app goes to sleep).
public struct HubOutage: Sendable, Equatable {
    private static let recovery: TimeInterval = 5
    private var answered = false
    private var lost: Date?
    private var returning: Date?
    private var dismissed = false

    /// In a conversation and in the Hub list, even on first launch or after dismissal.
    public var offlineSince: Date? { returning == nil ? lost : nil }
    /// Above the chat list, hold a visible notice through brief recoveries.
    public private(set) var showsBanner = false
    /// Wake only at a transition, without polling or relying on retry timing.
    public private(set) var nextChange: Date?

    public init() {}

    public static func summarize(_ count: Int) -> Bool { count > 2 }

    public mutating func observe(connected: Bool, at now: Date) {
        advance(to: now)
        if connected {
            answered = true
            if lost != nil && returning == nil { returning = now }
        } else {
            if lost == nil {
                lost = now
                dismissed = !answered
            }
            returning = nil
        }
        advance(to: now)
    }

    public mutating func dismiss() {
        dismissed = true
        showsBanner = false
        nextChange = returning?.addingTimeInterval(Self.recovery)
    }

    public mutating func advance(to now: Date) {
        guard let lost else { return }
        let stable = returning?.addingTimeInterval(Self.recovery)
        if let stable, now >= stable {
            self.lost = nil
            returning = nil
            dismissed = false
            showsBanner = false
            nextChange = nil
            return
        }
        let show = lost.addingTimeInterval(3)
        let expire = lost.addingTimeInterval(600)
        if now >= expire { dismissed = true }
        if !dismissed && returning == nil && now >= show { showsBanner = true }
        if dismissed { showsBanner = false }
        if let stable {
            nextChange = showsBanner ? min(stable, expire) : stable
        } else {
            nextChange = dismissed ? nil : (showsBanner ? expire : show)
        }
    }
}
