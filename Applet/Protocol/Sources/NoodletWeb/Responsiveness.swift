// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation
import SurfaceWire

/// What the app showing a page tells the person about it: whether it has drawn yet, and the
/// notice to show over it while it is starting or not responding.
@MainActor @Observable public final class NoodletActivity {
    public var drawn = false
    public var notice: SurfaceNotice?

    public init() {}
    /// Told whenever the notice changes, for what shows it somewhere else, such as a live view.
    @ObservationIgnored public var noticeChanged: ((SurfaceNotice?) -> Void)?
}

/// When a page counts as starting or not responding.
public struct NoodletResponsiveness: Sendable {
    public var startingAfter = Duration.seconds(1)
    public var unansweredFor = Duration.seconds(2)
    /// When the page began loading.
    public var began: ContinuousClock.Instant?
    public var drawn = false
    /// When the page was asked the question it has not answered yet.
    public var asked: ContinuousClock.Instant?

    public init() {}

    public func notice(at now: ContinuousClock.Instant) -> SurfaceNotice? {
        guard let began else { return nil }
        if !drawn { return now - began >= startingAfter ? .starting : nil }
        guard let asked, now - asked >= unansweredFor else { return nil }
        return .notResponding
    }
}

/// Whether a page keeps freezing. One long pause is fine, as a big game makes while it loads; freezing over
/// and over holds up everything else on the computer.
public struct NoodletFreezes: Sendable {
    public static let limit = 5, window = Duration.seconds(30)
    private var seen: [ContinuousClock.Instant] = []

    public init() {}

    /// Counts a freeze, saying whether that is too many of them within `window`.
    public mutating func again(at now: ContinuousClock.Instant) -> Bool {
        seen = seen.filter { now - $0 < Self.window } + [now]
        return seen.count >= Self.limit
    }
}

extension Duration {
    /// As the logs give it, such as "2.4 s".
    public var spoken: String {
        let (seconds, attoseconds) = components
        return String(format: "%.1f s", Double(seconds) + Double(attoseconds) / 1e18)
    }
}
