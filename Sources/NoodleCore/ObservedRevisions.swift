// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// Tells whoever read one of many records kept together by their IDs that this one changed, and not those who read others.
@MainActor public final class ObservedRevisions {
    @MainActor @Observable final class Revision { var value = 0 }
    private var revisions: [UUID: Revision] = [:]

    public init() {}

    /// Notes that the one reading now depends on this record, also while there is none yet.
    public func read(_ id: UUID) {
        let revision = revisions[id] ?? {
            let revision = Revision()
            revisions[id] = revision
            return revision
        }()
        _ = revision.value
    }

    public func changed(_ id: UUID) { revisions[id]?.value &+= 1 }

    /// Every record that is new, gone or different.
    public func changed<Record: Equatable>(from old: [UUID: Record], to new: [UUID: Record]) {
        for id in Set(old.keys).union(new.keys) where old[id] != new[id] { changed(id) }
    }
}
