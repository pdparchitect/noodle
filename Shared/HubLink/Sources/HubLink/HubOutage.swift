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

    /// The composer and bot dots use the same delay as the banner, but outlive dismissal.
    public private(set) var isOffline = false
    /// The first failed attempt at launch tells us nothing about when the Hub went away.
    public var offlineSince: Date? { isOffline ? lost : nil }
    /// Above the chat list, hold a visible notice through brief recoveries.
    public private(set) var showsBanner = false
    /// Wake only at a transition, without polling or relying on retry timing.
    public private(set) var nextChange: Date?

    public init() {}

    public static func summarize(_ count: Int) -> Bool { count > 2 }

    public mutating func observe(connected: Bool, at now: Date) {
        advance(to: now)
        if !answered {
            answered = connected
            isOffline = !connected
            return
        }
        if connected {
            // A blink before the delay elapsed must not shorten the next loss's grace period.
            if !isOffline {
                lost = nil
                nextChange = nil
            } else if returning == nil {
                returning = now
            }
        } else {
            if lost == nil { lost = now }
            returning = nil
        }
        advance(to: now)
    }

    public mutating func dismiss() {
        guard showsBanner else { return }
        dismissed = true
        showsBanner = false
        nextChange = returning?.addingTimeInterval(Self.recovery)
    }

    public mutating func advance(to now: Date) {
        guard let lost else { return }
        let stable = returning?.addingTimeInterval(Self.recovery)
        if let stable, now >= stable {
            self.lost = nil
            isOffline = false
            returning = nil
            dismissed = false
            showsBanner = false
            nextChange = nil
            return
        }
        let show = lost.addingTimeInterval(3)
        let expire = lost.addingTimeInterval(600)
        if now >= expire { dismissed = true }
        isOffline = now >= show
        showsBanner = isOffline && !dismissed
        if let stable {
            nextChange = showsBanner ? min(stable, expire) : stable
        } else {
            nextChange = dismissed ? nil : (showsBanner ? expire : show)
        }
    }
}
