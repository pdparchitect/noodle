// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class GroupSuspensionTests: XCTestCase {
    private struct Bot: SuspendableBot, Equatable {
        let name: String
        var archivedAt: Date?
        var suspendedUntil: Date?
    }

    func testSuspendAllBotsInGroupTakesEachBotOnce() {
        let now = Date(timeIntervalSince1970: 2_000_000_000), later = now.addingTimeInterval(3600)
        let free = Bot(name: "Free"), ended = Bot(name: "Ended", suspendedUntil: now.addingTimeInterval(-1))
        let hour = Bot(name: "Hour", suspendedUntil: later), always = Bot(name: "Always", suspendedUntil: .distantFuture)
        let archived = Bot(name: "Archived", archivedAt: now)
        let all = [free, ended, hour, always, archived]
        XCTAssertEqual(GroupSuspension.changed(all, until: later, now: now), [free, ended, hour], "One suspended until someone unsuspends it stays so")
        XCTAssertEqual(GroupSuspension.changed(all, until: nil, now: now), [hour, always])
        XCTAssertFalse(GroupSuspension.isComplete(all, now: now))
        XCTAssertTrue(GroupSuspension.isComplete([hour, always, archived], now: now))
        XCTAssertFalse(GroupSuspension.isComplete([archived], now: now), "Nothing to unsuspend")
        XCTAssertFalse(GroupSuspension.isComplete([Bot](), now: now))
    }
}
