// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleLaunchChecks

@Suite struct AppRunningNoteTests {
    private func withNote(_ body: (AppRunningNote) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(AppRunningNote(folder: folder))
    }

    @Test func onlyAnAppThatEndedWithoutQuittingIsOpenedAgain() {
        withNote { note in
            #expect(!note.takesOver(isRunning: false, last: nil), "it never ran")
            #expect(!note.start(), "a person opened it")
            #expect(!note.takesOver(isRunning: true, last: nil), "it is running")
            #expect(note.takesOver(isRunning: false, last: nil), "it ended without quitting")
            #expect(note.start(), "its helper opened it")
            #expect(!note.start(), "the next time a person did")
            note.quit()
            #expect(!note.takesOver(isRunning: false, last: nil), "it quit")
        }
    }

    @Test func anAppThatEndsAsSoonAsItIsOpenedIsLeftClosed() {
        withNote { note in
            note.start()
            let now = Date()
            #expect(!note.takesOver(isRunning: false, last: now.addingTimeInterval(-5), now: now))
            #expect(note.takesOver(isRunning: false, last: now.addingTimeInterval(-AppRunningNote.shortest), now: now))
        }
    }
}
