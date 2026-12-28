// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Which of a person's computers, or browsers, their Hub still has, so a device stops offering a deleted one. A Hub that
/// keeps them to its own app lists none, as Pion's does, so an empty list says nothing until one was listed.
public struct HubKept: Equatable, Sendable {
    private var ids: Set<UUID>?

    public init() {}

    /// Takes the Hub's list as it is now.
    public mutating func listed(_ now: some Sequence<UUID>) {
        let now = Set(now)
        if ids != nil || !now.isEmpty { ids = now }
    }

    /// Whether the Hub may still have it: false only once it is known to be gone.
    public func mayHave(_ id: UUID) -> Bool { ids?.contains(id) ?? true }
}
