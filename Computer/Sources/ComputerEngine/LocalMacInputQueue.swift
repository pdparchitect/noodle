// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import LocalMacCore

/// Coalesce consecutive motion, retaining the order of every button/key edge.
struct LocalMacInputQueue {
    private var events: [LocalMacInput] = []
    /// Invalidate a waiting paste if input could have changed the focused field.
    private(set) var pasteTarget = 0

    mutating func invalidatePaste() { pasteTarget += 1 }

    @MainActor static func waitForPaste(timeout: Duration = .seconds(1), valid: () -> Bool, empty: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            guard valid(), ContinuousClock.now < deadline else { throw LocalMacError("Paste is unavailable right now.") }
            if empty() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    var isEmpty: Bool { events.isEmpty }
    mutating func append(_ event: LocalMacInput) -> Bool {
        if [.activate, .reset, .down, .keyDown, .text].contains(event.kind) { invalidatePaste() }
        if event.kind == .reset {
            if let id = event.previewID {
                events.removeAll { $0.previewID == id }
                events.append(event)
            } else { events = [event] }
            return true
        }
        if event.kind == .move, events.last?.kind == .move,
           events.last?.previewID == event.previewID, events.last?.geometryID == event.geometryID {
            events[events.count - 1] = event; return true
        }
        guard events.count < 512 else {
            // Backpressure must release input, never silently lose a key-up.
            invalidatePaste()
            events = [LocalMacInput(.reset)]; return false
        }
        events.append(event); return true
    }
    mutating func next() -> LocalMacInput? { events.isEmpty ? nil : events.removeFirst() }
    mutating func remove(previewID: UUID) { invalidatePaste(); events.removeAll { $0.previewID == previewID } }
    mutating func removeAll() { invalidatePaste(); events.removeAll() }
}
