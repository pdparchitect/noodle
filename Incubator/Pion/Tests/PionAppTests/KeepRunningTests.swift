// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleLaunchChecks
import UserNotifications
import XCTest

/// Pion says when it is not running: a notice waits a few minutes ahead, and Pion keeps moving it on while it runs.
@MainActor final class KeepRunningTests: XCTestCase {
    private var waiting: [UNNotificationRequest] = []
    private var state = AppKeeper.State.on

    private func keepRunning() -> KeepRunning {
        KeepRunning(read: { self.state }, turn: { self.state = $0 ? .on : .off },
                    schedule: { self.waiting = $0 })
    }

    func testANoticeWaitsAheadThenRepeatsEveryHour() throws {
        let keeping = keepRunning()
        keeping.start()
        let triggers = try waiting.map { try XCTUnwrap($0.trigger as? UNTimeIntervalNotificationTrigger) }
        XCTAssertEqual(triggers.map(\.timeInterval), [300, 3600])
        XCTAssertEqual(triggers.map(\.repeats), [false, true])
        XCTAssertEqual(Set(waiting.map(\.identifier)).count, 2)
    }

    func testNothingWaitsWhileTheMacSleepsOrTheSwitchIsOff() throws {
        let keeping = keepRunning()
        keeping.start()
        keeping.sleep()
        XCTAssertTrue(waiting.isEmpty, "waking the Mac must not say Pion stopped")
        keeping.beat()
        XCTAssertTrue(waiting.isEmpty, "nor may a beat on the way to sleep")
        keeping.wake()
        XCTAssertEqual(waiting.count, 2)
        try keeping.set(false)
        XCTAssertTrue(waiting.isEmpty)
        try keeping.set(true)
        XCTAssertEqual(waiting.count, 2)
    }

    func testTurnedOffInLoginItemsIsNoticed() {
        let keeping = keepRunning()
        keeping.start()
        XCTAssertFalse(keeping.needsAttention)
        state = .needsApproval
        keeping.beat()
        XCTAssertTrue(keeping.needsAttention)
        XCTAssertTrue(waiting.isEmpty)
    }

    func testAScenarioNeverAsksToBeKeptRunning() {
        XCTAssertFalse(KeepRunning(read: { .off }, turn: { _ in }, schedule: { _ in }).needsAttention)
    }
}
