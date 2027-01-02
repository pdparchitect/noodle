// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// What a person pinned in a Hub's own space, which the Hub keeps for all their devices: conversations, noodlets,
/// computers and browsers, by their IDs on the Hub. A device keeps the dates with whatever they belong to.
@MainActor public protocol HubPins: AnyObject {
    var pairing: HubPairing { get }
    var pinDates: [UUID: Date] { get }
    func setPinnedAt(_ date: Date?, of id: UUID)
}

extension HubPins {
    /// In order.
    public var pins: [UUID] { Self.pinOrder(pinDates) }

    public nonisolated static func pinOrder(_ dates: [UUID: Date]) -> [UUID] {
        dates.sorted { $0.value < $1.value }.map(\.key)
    }

    /// Pins or unpins for every device. It shows here at once, and goes back when the Hub refuses.
    public func setPinned(_ pinned: Bool, _ id: UUID) async throws {
        let before = pinDates[id]
        guard (before != nil) != pinned else { return }
        setPinnedAt(pinned ? Date() : nil, of: id)
        do {
            _ = try await pairing.request(.pin(LinkPin(conversationID: id, pinned: pinned)))
        } catch {
            setPinnedAt(before, of: id)
            throw error
        }
    }

    /// Puts the pins shown in this order on the Hub, for every device. It shows here at once, and goes back when the Hub
    /// refuses.
    public func arrangePins(_ shown: [UUID]) async throws {
        let order = PinOrder.arranged(pins, as: shown), before = pinDates
        for (id, date) in PinOrder.dates(before, as: order) { setPinnedAt(date, of: id) }
        do {
            _ = try await pairing.request(.arrangePins(order))
        } catch {
            for (id, date) in before { setPinnedAt(date, of: id) }
            throw error
        }
    }
}
