// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import XCTest
@testable import Noodle

final class ScreenPointTests: XCTestCase {
    private let display = CGRect(x: -6000, y: -500, width: 6000, height: 4000)

    func testFrontWindowWinsWithoutReadingContent() {
        let point = CGPoint(x: -900, y: 50)
        func window(_ id: Int, _ rect: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: 12),
             kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowLayer as String: 0]
        }
        var systemOverlay = window(9, display)
        systemOverlay[kCGWindowLayer as String] = 23
        let windows = [systemOverlay, window(1, display), window(2, .zero), window(3, display), window(4, display)]
        XCTAssertEqual(ScreenPoint.window(at: point, in: windows, excluding: [1])?.id, 3)
        XCTAssertNil(ScreenPoint.window(at: .zero, in: windows, excluding: []))
    }

    func testWindowClipsElementAndIsKeptAtNativeSize() {
        let frame = CGRect(x: -100, y: 0, width: 400, height: 300)
        let target = ScreenPoint(point: .init(x: -80, y: 55), display: display,
            window: .init(id: 1, pid: 2, frame: frame), element: .init(x: -150, y: 40, width: 200, height: 20))
        XCTAssertEqual(target.mark, CGRect(x: -100, y: 40, width: 150, height: 20))
        XCTAssertEqual(target.crop(scale: 2), frame)
    }

    func testDesktopAndUndifferentiatedContentGetASquare() {
        for element in [nil, display, CGRect.zero] {
            let target = ScreenPoint(point: .init(x: -1, y: -499), display: display, window: nil, element: element)
            XCTAssertEqual(target.mark, CGRect(x: -80, y: -500, width: 80, height: 80))
            XCTAssertEqual(target.crop(scale: 2), CGRect(x: -1200, y: -500, width: 1200, height: 1200))
        }
    }

    func testLargeWindowCropFollowsPointerEvenNearCorners() {
        for point in [CGPoint(x: -5999, y: 3499), CGPoint(x: -3200, y: 800)] {
            let target = ScreenPoint(point: point, display: display, window: .init(id: 5, pid: 12, frame: display), element: nil)
            let crop = target.crop(scale: 1)
            XCTAssertTrue(display.contains(crop))
            XCTAssertTrue(crop.contains(target.mark))
            XCTAssertEqual(crop.size, CGSize(width: 2400, height: 2400))
            if point.y == 800 { XCTAssertEqual(crop.midX, point.x); XCTAssertEqual(crop.midY, point.y) }
        }
    }

    func testCommentPrefersSideWithRoomAndUsesVerticalSpaceOnNarrowScreens() {
        let size = CGSize(width: 350, height: 460)
        XCTAssertEqual(ScreenPoint.commentEdge(at: .init(x: -5, y: 500), size: size, visible: display), .minX)
        XCTAssertEqual(ScreenPoint.commentEdge(at: .init(x: -5990, y: 10), size: size, visible: display), .maxX)
        let narrow = CGRect(x: 0, y: 0, width: 600, height: 1050)
        XCTAssertEqual(ScreenPoint.commentEdge(at: .init(x: 300, y: 100), size: size, visible: narrow), .maxY)
    }
}
