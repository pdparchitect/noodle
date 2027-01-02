// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Testing
@testable import NoodleWindowsApp

@MainActor struct ProfileGroupTests {
    @Test func cardUsesOnlyVisibleMembershipsAndOrdersByNewestMessage() {
        let bot = UUID(), now = Date()
        func group(_ name: String, _ member: UUID, kept: UUID? = nil) -> LinkGroup {
            LinkGroup(id: UUID(), draft: .init(name: name, botIDs: [member], keptAs: kept), createdAt: now)
        }
        var first = group("First", bot), archived = group("Archived", bot)
        let hidden = group("Hidden", bot), second = group("Second", bot)
        archived.archivedAt = now
        func rows() -> [String] {
            let candidates = [first, second, archived, hidden, group("Other", UUID()), group("Mirror", bot, kept: UUID())]
            return ProfileCard.memberships(of: bot, in: candidates) { item in
                guard item.id != hidden.id else { return nil }
                return ("hub/" + item.id.uuidString, item.id == first.id ? now : now.addingTimeInterval(-60))
            }.map(\.chat)
        }
        #expect(rows() == [first, second].map { "hub/" + $0.id.uuidString })
        first.draft.botIDs = []
        #expect(rows() == ["hub/" + second.id.uuidString])
        #expect(ProfileGroups.showsInline(count: 3))
        #expect(!ProfileGroups.showsInline(count: 4))
    }
}
