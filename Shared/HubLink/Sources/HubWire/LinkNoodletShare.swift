// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Encode with JSONEncoder and send in ordered pieces. Both trees contain only relative names
/// and regular files. Personal data, secret storage and permission choices have no wire fields.
public struct LinkNoodletShare: Codable, Equatable, Sendable {
    public static let maximumBytes = 48 << 20
    public let sourceID: UUID
    /// For a new share, nil includes future Hub members and a nonempty list selects people.
    /// Send [] for Update. It keeps the current audience and never recreates a withdrawn copy.
    public let people: [UUID]?
    public let files: [String: Data]
    /// Used only for a new copy. Updates preserve both saves and audience.
    public let sharedData: [String: Data]?

    public init(sourceID: UUID, people: [UUID]?, files: [String: Data], sharedData: [String: Data]? = nil) {
        self.sourceID = sourceID
        self.people = people
        self.files = files
        self.sharedData = sharedData
    }
}

public struct LinkNoodletUpload: Codable, Equatable, Sendable {
    public static let maximumBytes = 64 << 20
    public let id: UUID
    public let offset: Int
    public let total: Int
    public let data: Data

    public init(id: UUID, offset: Int, total: Int, data: Data) {
        self.id = id
        self.offset = offset
        self.total = total
        self.data = data
    }
}

public struct LinkNoodletSharing: Codable, Equatable, Sendable {
    public let ownerID: UUID
    public let ownerName: String
    public let sourceID: UUID
    public let isOwner: Bool
    /// Only the owner receives a selected audience. On an existing copy [] means owner only.
    /// Nil for an owner includes everyone, including future members.
    public let people: [UUID]?

    /// With incoming shares off, changing everyone to a fixed list also removes future members.
    /// Compare identities, not counts. Replacing one person with another adds access.
    public static func narrows(_ proposed: [UUID]?, from current: [UUID]?) -> Bool {
        guard let proposed else { return false }
        guard let current else { return true }
        return Set(proposed).isStrictSubset(of: Set(current))
    }

    public static let removalAdvice = "Sharing is off. Keep only the people who still need access. New members won’t be added. Clear all names for owner-only access."

    public init(ownerID: UUID, ownerName: String, sourceID: UUID, isOwner: Bool, people: [UUID]? = nil) {
        self.ownerID = ownerID
        self.ownerName = ownerName
        self.sourceID = sourceID
        self.isOwner = isOwner
        self.people = people
    }
}
