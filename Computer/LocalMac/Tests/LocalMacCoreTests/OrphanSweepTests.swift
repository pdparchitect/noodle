// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import LocalMacCore

final class OrphanSweepTests: XCTestCase {
    let a = UUID(), b = UUID()
    let start = Date(timeIntervalSinceReferenceDate: 0)
    func testOrphanExpiresOnlyAfterTheWholeGracePeriod() {
        var sweep = LocalMacOrphanSweep(grace: 300)
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start), [])
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start + 299), [])
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start + 300), [a])
    }
    /// A lent account may also be signed in by its person, with Fast User Switching; that login is never theirs to end.
    func testOnlyAccountsNoodleComputerMadeAreSignedOut() {
        let made = LocalMacAccount(computerID: UUID(), ownerUID: 501, uid: 502, directoryID: UUID(), display: .init())
        let lent = LocalMacAccount(computerID: UUID(), ownerUID: 501, uid: 503, directoryID: UUID(), display: .init(),
                                   existing: .init(name: "client", home: "/Users/client"))
        XCTAssertEqual(LocalMacOrphanSweep.signsOut([made, lent]).map(\.computerID), [made.computerID])
    }
    func testAttachedDesktopIsNeverAnOrphan() {
        var sweep = LocalMacOrphanSweep(grace: 0)
        XCTAssertEqual(sweep.expired(signedIn: [a, b], attached: [a], now: start), [b])
    }
    func testReconnectRestartsTheClock() {
        var sweep = LocalMacOrphanSweep(grace: 300)
        _ = sweep.expired(signedIn: [a], attached: [], now: start)
        _ = sweep.expired(signedIn: [a], attached: [a], now: start + 200)
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start + 400), [])
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start + 700), [a])
    }
    func testLogoutRestartsTheClock() {
        var sweep = LocalMacOrphanSweep(grace: 300)
        _ = sweep.expired(signedIn: [a], attached: [], now: start)
        _ = sweep.expired(signedIn: [], attached: [], now: start + 200)
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start + 400), [])
    }
    func testFailedReleaseIsRetried() {
        var sweep = LocalMacOrphanSweep(grace: 300)
        _ = sweep.expired(signedIn: [a], attached: [], now: start)
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start + 300), [a])
        XCTAssertEqual(sweep.expired(signedIn: [a], attached: [], now: start + 330), [a])
    }
}
