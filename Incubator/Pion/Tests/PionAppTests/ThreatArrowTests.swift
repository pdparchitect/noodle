import SwiftUI
import XCTest

final class ThreatArrowTests: XCTestCase {
    func testArrowheadFollowsTheIncomingCurve() throws {
        for tip in [CGPoint(x: 44, y: -260), CGPoint(x: 160, y: 85), CGPoint(x: 90, y: 0),
                    CGPoint(x: 0, y: 80), CGPoint(x: -120, y: -60)] {
            let arrow = ThreatArrow(from: .zero, to: tip)
            var lastControl: CGPoint?
            arrow.shaft.forEach { element in
                if case let .curve(_, _, control2) = element { lastControl = control2 }
            }
            var corners: [CGPoint] = []
            arrow.head.forEach { element in
                if case let .move(point) = element { XCTAssertEqual(point, tip) }
                if case let .line(point) = element { corners.append(point) }
            }
            let control = try XCTUnwrap(lastControl)
            guard corners.count == 2 else { return XCTFail("Expected two wings") }
            let base = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
            let angle = atan2(tip.y - base.y, tip.x - base.x)
            XCTAssertEqual(angle, atan2(tip.y - control.y, tip.x - control.x), accuracy: 0.0001)
            if tip.y == 0 { XCTAssertEqual(angle, 0, accuracy: 0.0001) }
            else { XCTAssertGreaterThan(angle * tip.y, 0) }
            if tip.x > 0 { XCTAssertTrue(corners.allSatisfy { $0.x < tip.x }) }
        }
    }
}
