// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// When to tell the person that the disk is nearly full: once as it gets there, and not again until it has recovered,
/// however often it is looked at and whether or not the app was opened again in between.
public struct LowDiskWarning {
    /// macOS closes sandboxed apps to clear their caches when less than about this much is free.
    public static let low: Int64 = 15_000_000_000
    /// Well above it, so a disk that hovers around it warns once.
    public static let recovered: Int64 = 20_000_000_000
    private static let givenKey = "LowDiskWarningGiven"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Whether to warn now that `free` bytes are left.
    public func isDue(free: Int64) -> Bool {
        if free >= Self.recovered { defaults.removeObject(forKey: Self.givenKey) }
        guard free < Self.low, !defaults.bool(forKey: Self.givenKey) else { return false }
        defaults.set(true, forKey: Self.givenKey)
        return true
    }
}
