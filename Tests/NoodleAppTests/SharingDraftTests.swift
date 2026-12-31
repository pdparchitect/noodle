// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import XCTest
@testable import Noodle

final class SharingDraftTests: XCTestCase {
    @MainActor func testPeopleApplyOnlyChangesTheHubDraft() async {
        let home = URL(filePath: "/Home"), work = URL(filePath: "/Work")
        let person = UUID()
        let saved = [home: Set([person])]
        var draft = saved
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let selection = BotSharingPicker.people(on: work, in: binding)
        var people = selection.wrappedValue
        people.insert(person)
        XCTAssertEqual(draft, saved)
        selection.wrappedValue = people
        XCTAssertEqual(draft, [home: [person], work: [person]])
        XCTAssertNil(saved[work])
    }
}
