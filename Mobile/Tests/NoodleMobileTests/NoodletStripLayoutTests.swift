// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NoodleMobile

final class NoodletStripLayoutTests: XCTestCase {
    func testPortraitCornersAndNarrowFallback() {
        for (width, top, corners) in [(393, 59, true), (430, 62, true), (428, 47, true),
                                       (375, 44, false), (390, 47, true), (375, 20, false)] {
            let strip = NoodletStripLayout(width: CGFloat(width), height: 900, top: CGFloat(top),
                                          leading: 0, trailing: 0, phone: true, compactPlayer: false, largeText: false)
            XCTAssertEqual(strip.usesCorners, corners)
            XCTAssertEqual(strip.height, CGFloat(top + (corners ? 0 : 52)))
            XCTAssertGreaterThanOrEqual(strip.controlsTop, 0)
            XCTAssertLessThanOrEqual(strip.controlsTop + 44, strip.height)
            if corners {
                XCTAssertGreaterThanOrEqual(CGFloat(width) / 2 - strip.trailing - 2 * strip.targetWidth, top >= 51 ? 90 : 104)
            }
        }
    }

    func testTightNotchUsesTheFullBandAndTwoFortyPointTargets() {
        let strip = NoodletStripLayout(width: 390, height: 844, top: 47, leading: 0, trailing: 0,
                                      phone: true, compactPlayer: false, largeText: false)
        XCTAssertTrue(strip.usesCorners)
        XCTAssertEqual(strip.trailing, 8)
        XCTAssertEqual(strip.leading, 8)
        XCTAssertEqual(strip.targetWidth, 40)
        XCTAssertEqual(strip.targetHeight, 47)
        XCTAssertEqual(strip.controlsTop, 0)
        XCTAssertEqual(strip.pageTop(autoHide: true), 47)
        XCTAssertEqual(strip.pageTop(autoHide: false), 47)
    }

    func testHiddenRowLeavesOnlyTheSafeInsetOnTabletAndLandscape() {
        for (width, height, top, phone) in [(820, 1180, 24, false), (852, 393, 0, true), (375, 667, 20, true)] {
            let strip = NoodletStripLayout(width: CGFloat(width), height: CGFloat(height), top: CGFloat(top),
                                          leading: 0, trailing: 0, phone: phone, compactPlayer: false, largeText: false)
            XCTAssertFalse(strip.usesCorners)
            XCTAssertEqual(strip.pageTop(autoHide: true), CGFloat(top))
            XCTAssertEqual(strip.pageTop(autoHide: false), CGFloat(top + 52))
        }
    }

    func testLandscapeReservesBothEdges() {
        for left: CGFloat in [0, 59] {
            let strip = NoodletStripLayout(width: 852, height: 393, top: 0, leading: left,
                                          trailing: 59 - left, phone: true, compactPlayer: false, largeText: false)
            XCTAssertFalse(strip.usesCorners)
            XCTAssertGreaterThan(strip.leading, left)
            XCTAssertGreaterThan(strip.trailing, 59 - left)
            XCTAssertEqual(strip.height, 52)
        }
    }

    func testWindowTabletAndLargerTypeStayBelowInset() {
        for (phone, compact, large) in [(true, true, false), (false, false, false), (true, false, true)] {
            let strip = NoodletStripLayout(width: 430, height: 932, top: 59, leading: 0, trailing: 0,
                                          phone: phone, compactPlayer: compact, largeText: large)
            XCTAssertFalse(strip.usesCorners)
            XCTAssertGreaterThanOrEqual(strip.controlsTop, 59)
            XCTAssertGreaterThanOrEqual(strip.height - strip.controlsTop, 44)
        }
    }
}
