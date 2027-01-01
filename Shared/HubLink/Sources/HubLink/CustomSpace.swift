// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// A space the person made: bots and groups from any Hub, and on a Mac its own, with pins of its own.
public struct CustomSpace: Identifiable, Codable, Hashable, Sendable {
    /// A bot's or group's conversation, or among the pins also a noodlet, computer or browser, as every device names
    /// it: on a Hub, by the Hub's key and its ID there; with no Hub, by its ID on the one Mac that has it.
    public struct Member: Codable, Hashable, Sendable {
        public var hub: String?
        public var id: UUID

        private enum CodingKeys: String, CodingKey { case hub, id = "conversation" }

        public init(hub: String?, id: UUID) {
            self.hub = hub
            self.id = id
        }
    }

    /// All itself, which holds everything: only the pins shown in it are kept.
    public static let allID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    public let id: UUID
    public var name: String
    /// Kept while out of reach, such as on a Hub that was left, so they come back with it.
    public var members: [Member]
    /// In the order they were pinned.
    public var pins: [Member]
    /// Where the person put it among the others, lowest first; nil for spaces made before they could be moved.
    public var position: Double?

    public init(id: UUID = UUID(), name: String, members: [Member] = [], pins: [Member] = [], position: Double? = nil) {
        self.id = id
        self.name = name
        self.members = members
        self.pins = pins
        self.position = position
    }
}

/// The spaces the person made, in their order, and what All has pinned, kept on this device in one file.
@MainActor @Observable public final class SpaceList {
    /// Those made and, once its pins were changed on any device, All.
    public private(set) var kept: [CustomSpace] = []
    public var spaces: [CustomSpace] { kept.filter { $0.id != CustomSpace.allID } }
    /// What this device had pinned in All before its pins were kept here, which it shows until they are.
    @ObservationIgnored public var firstPins: () -> [CustomSpace.Member] = { [] }
    /// Hubs still missing their old pins when this device first saves All.
    @ObservationIgnored public var unloadedPinHubs: () -> Set<String> = { [] }
    @ObservationIgnored private var pendingPinHubs: Set<String> = []
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let save: (Data, URL) throws -> Void
    /// Each edit made here: the spaces saved and those deleted, for iCloud to carry to the person's other devices.
    @ObservationIgnored public var onChange: ((_ saved: [UUID], _ deleted: [UUID]) -> Void)?

    private struct Stored: Codable {
        var version = 1
        var spaces: [CustomSpace]
        var pendingPinHubs: Set<String>?
    }

    /// Windows supplies NoodleCore's AtomicFile writer so child processes cannot inherit the temporary file.
    public init(file: URL, save: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.save = { data, destination in
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try save(data, destination)
        }
        self.file = file
        reload()
    }

    #if os(Windows)
    /// Windows serializes edits and writes off the main actor. Stage the entire edit,
    /// including pending pin imports, without publishing any of it before the save.
    private init(copying list: SpaceList, save: @escaping (Data, URL) throws -> Void) {
        file = list.file
        kept = list.kept
        pendingPinHubs = list.pendingPinHubs
        firstPins = list.firstPins
        unloadedPinHubs = list.unloadedPinHubs
        self.save = save
    }

    public func edit<Value>(_ change: (SpaceList) throws -> Value,
                            saving: (Data, URL) async throws -> Void) async throws -> Value {
        var data: Data?
        let draft = SpaceList(copying: self) { bytes, _ in data = bytes }
        let value = try change(draft)
        if let data {
            try await saving(data, file)
            pendingPinHubs = draft.pendingPinHubs
            kept = draft.kept
        }
        return value
    }
    #endif

    public func reload() {
        let stored = try? JSONDecoder().decode(Stored.self, from: Data(contentsOf: file))
        kept = Self.ordered(stored?.spaces ?? [])
        pendingPinHubs = stored?.pendingPinHubs ?? []
    }

    /// Append once, saving the remaining Hubs with the pins so a later unpin survives a restart.
    public func importFirstPins(from loaded: Set<String>) throws {
        let ready = pendingPinHubs.intersection(loaded)
        guard !ready.isEmpty, let index = kept.firstIndex(where: { $0.id == CustomSpace.allID }) else { return }
        var updated = kept
        var seen = Set(updated[index].pins)
        for pin in firstPins() {
            guard let hub = pin.hub, ready.contains(hub), seen.insert(pin).inserted else { continue }
            updated[index].pins.append(pin)
        }
        try write(updated, pending: pendingPinHubs.subtracting(ready))
        onChange?([CustomSpace.allID], [])
    }

    /// What the person's other devices changed, kept without being handed on again. The first pins of All to arrive are
    /// joined by those this device had, which are handed on.
    public func applyRemote(saved: [CustomSpace], deleted: [UUID]) {
        var saved = saved, joined = false
        if let all = saved.firstIndex(where: { $0.id == CustomSpace.allID }), !kept.contains(where: { $0.id == CustomSpace.allID }) {
            let own = firstPins().filter { !saved[all].pins.contains($0) }
            saved[all].pins += own
            joined = !own.isEmpty
        }
        let replaced = Set(saved.map(\.id)).union(deleted)
        do { try write(kept.filter { !replaced.contains($0.id) } + saved) } catch { return }
        if joined { onChange?([CustomSpace.allID], []) }
    }

    public func space(_ id: UUID) -> CustomSpace? {
        kept.first { $0.id == id } ?? (id == CustomSpace.allID ? CustomSpace(id: id, name: "", pins: firstPins()) : nil)
    }

    @discardableResult
    public func add(named name: String) throws -> CustomSpace {
        let space = CustomSpace(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                position: (spaces.compactMap(\.position).max() ?? 0) + 1)
        try write(kept + [space])
        onChange?([space.id], [])
        return space
    }

    public func rename(_ id: UUID, to name: String) throws {
        try update(id) { $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Only the space goes; its bots and groups stay where they are.
    public func delete(_ id: UUID) throws {
        try write(kept.filter { $0.id != id })
        onChange?([], [id])
    }

    /// As a list's drag hands it over. A space dropped between two with places takes the middle, so only it is sent;
    /// otherwise every space is given a place.
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) throws {
        let spaces = spaces, all = kept.filter { $0.id == CustomSpace.allID }
        var updated = spaces
        updated.move(fromOffsets: source, toOffset: destination)
        guard updated.map(\.id) != spaces.map(\.id) else { return }
        if source.count == 1, spaces.allSatisfy({ $0.position != nil }),
           let moved = updated.firstIndex(where: { $0.id == spaces[source.first!].id }),
           let place = Self.place(after: moved > 0 ? updated[moved - 1].position : nil,
                                  before: moved < updated.count - 1 ? updated[moved + 1].position : nil) {
            updated[moved].position = place
            try write(updated + all)
            onChange?([updated[moved].id], [])
        } else {
            for index in updated.indices { updated[index].position = Double(index + 1) }
            try write(updated + all)
            onChange?(updated.map(\.id), [])
        }
    }

    /// Between two places, or one past either end; nil once they are too close to tell apart.
    private static func place(after: Double?, before: Double?) -> Double? {
        let place = switch (after, before) {
        case let (after?, before?): (after + before) / 2
        case let (after?, nil): after + 1
        case let (nil, before?): before - 1
        case (nil, nil): 1.0
        }
        return place != after && place != before ? place : nil
    }

    /// Leaving a space also drops the pin there.
    public func setMember(_ isMember: Bool, _ member: CustomSpace.Member, of id: UUID) throws {
        try update(id) { space in
            if isMember {
                if !space.members.contains(member) { space.members.append(member) }
            } else {
                space.members.removeAll { $0 == member }
                space.pins.removeAll { $0 == member }
            }
        }
    }

    /// Pins last; pinning again moves it there.
    public func setPinned(_ pinned: Bool, _ member: CustomSpace.Member, in id: UUID) throws {
        try update(id) { space in
            space.pins.removeAll { $0 == member }
            if pinned { space.pins.append(member) }
        }
    }

    /// Puts the pins shown in this order, among those out of reach.
    public func arrangePins(_ shown: [CustomSpace.Member], in id: UUID) throws {
        try update(id) { $0.pins = PinOrder.arranged($0.pins, as: shown) }
    }

    private func update(_ id: UUID, _ change: (inout CustomSpace) -> Void) throws {
        guard let space = space(id) else { return }
        var updated = space
        change(&updated)
        guard updated != space else { return }
        try write(kept.filter { $0.id != id } + [updated])
        onChange?([id], [])
    }

    private func write(_ updated: [CustomSpace], pending: Set<String>? = nil) throws {
        let firstAll = !kept.contains { $0.id == CustomSpace.allID } && updated.contains { $0.id == CustomSpace.allID }
        let remaining = firstAll ? unloadedPinHubs() : (pending ?? pendingPinHubs)
        let stored = Stored(spaces: updated, pendingPinHubs: remaining.isEmpty ? nil : remaining)
        try save(JSONEncoder().encode(stored), file)
        pendingPinHubs = remaining
        kept = Self.ordered(updated)
    }

    /// Those without a place first, by name, then by place.
    private static func ordered(_ spaces: [CustomSpace]) -> [CustomSpace] {
        spaces.sorted { lhs, rhs in
            if lhs.position != rhs.position { return (lhs.position ?? -.infinity) < (rhs.position ?? -.infinity) }
            return switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }
}

#if !canImport(SwiftUI)
extension Array {
    /// SwiftUI's reordering, as a list's drag hands it over, where there is no SwiftUI.
    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.map { self[$0] }
        let before = source.filter { $0 < destination }.count
        for index in source.reversed() { remove(at: index) }
        insert(contentsOf: moving, at: destination - before)
    }
}
#endif
