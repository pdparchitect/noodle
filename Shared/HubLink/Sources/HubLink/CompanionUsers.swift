// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Who uses a computer or browser. A missing bot still counts, but never takes a picture slot.
public struct CompanionUsers: Equatable, Sendable {
    public let pictureIDs: [UUID]
    public let otherCount: Int
    public let names: [String]
    public let unknownCount: Int

    public init(botIDs: [UUID], editing: UUID? = nil, name: (UUID) -> String?) {
        var seen = Set<UUID>()
        var ids = botIDs.filter { seen.insert($0).inserted }
        if let editing, let index = ids.firstIndex(of: editing) {
            ids.insert(ids.remove(at: index), at: 0)
        }
        var pictures: [UUID] = [], names: [String] = []
        for id in ids {
            guard let text = name(id)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            names.append(text)
            if pictures.count < 3 { pictures.append(id) }
        }
        self.names = names
        pictureIDs = pictures
        otherCount = ids.count - pictures.count
        unknownCount = ids.count - names.count
    }

    public var usage: String? {
        var people = names
        if unknownCount > 0 {
            let other = names.isEmpty ? "" : "other "
            people.append(unknownCount == 1 ? (names.isEmpty ? "one bot" : "one other bot") : "\(unknownCount) \(other)bots")
        }
        return people.isEmpty ? nil : "Used by \(people.formatted(.list(type: .and)))"
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// The leading picture is the bot being edited, when it already uses the item.
public struct CompanionPictures<Picture: View>: View {
    private let users: CompanionUsers
    private let size: CGFloat
    private let picture: (UUID, CGFloat) -> Picture

    public init(_ users: CompanionUsers, size: CGFloat = 26, @ViewBuilder picture: @escaping (UUID, CGFloat) -> Picture) {
        self.users = users
        self.size = size
        self.picture = picture
    }

    public var body: some View {
        if let usage = users.usage {
            HStack(spacing: 4) {
                HStack(spacing: -size * 0.28) {
                    ForEach(users.pictureIDs, id: \.self) { id in
                        picture(id, size)
                            .clipShape(Circle())
                            .overlay { Circle().strokeBorder(.background, lineWidth: 1.5) }
                    }
                }
                if users.otherCount > 0 {
                    Text("+\(users.otherCount)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(usage)
            .help(usage)
        }
    }
}
#endif
