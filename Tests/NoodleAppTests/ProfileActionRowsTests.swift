// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Testing
import NoodleRuntimeSettings
@testable import Noodle

struct ProfileActionRowsTests {
    @Test func fourOrFewerActionsStayOnOneRow() {
        #expect(ProfileActionRows.split(Array(1...4)) == [[1, 2, 3, 4]])
        #expect(ProfileActionRows.split(Array(1...2)) == [[1, 2]])
    }

    @Test func moreActionsWrapIntoEvenRowsOfAtMostFour() {
        #expect(ProfileActionRows.split(Array(1...5)) == [[1, 2, 3], [4, 5]])
        #expect(ProfileActionRows.split(Array(1...6)) == [[1, 2, 3], [4, 5, 6]])
        #expect(ProfileActionRows.split(Array(1...7)) == [[1, 2, 3, 4], [5, 6, 7]])
    }
}

/// An archived bot's or group's profile, in every app: nothing else applies until it is brought back, so it offers
/// Unarchive, and Delete, which asks first.
@MainActor struct ArchivedProfileActionsTests {
    @Test func anArchivedProfileOffersUnarchiveAndDeleteThatAsksFirst() {
        var unarchived = false, deleted = false
        let actions = ProfileCardAction.archived("Group", deletionMessage: "Delete CBK Dev and its messages?",
                                                 unarchive: { unarchived = true }, delete: { deleted = true })
        #expect(actions.map(\.id) == ["Unarchive", "Delete"])

        guard case let .button(_, _, _, disabled, unarchive) = actions[0].kind else { Issue.record("Unarchive is a button"); return }
        #expect(!disabled)
        unarchive()
        #expect(unarchived)

        guard case let .delete(noun, message, delete) = actions[1].kind else { Issue.record("Delete asks first"); return }
        #expect(noun == "Group")
        #expect(message == "Delete CBK Dev and its messages?")
        #expect(!deleted)
        delete()
        #expect(deleted)
    }
}
