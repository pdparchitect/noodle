import SwiftUI
import XCTest

final class ThreatArrowTests: XCTestCase {
    @MainActor func testSummaryFitsWithALongBlockFirstLink() throws {
        let counts = [("Open Threats", 26), ("High or Critical Risk", 23), ("Mitigated", 0), ("Needs Verification", 25)]
        let bar = SummaryBar(counts: counts) {
            Divider().frame(height: 36)
            Button {} label: {
                HStack {
                    summaryStat("Block First · 12 closed · 0 rerouted · −36 pts",
                                "Deployment workspace (write) → Production cluster (admin)", wide: true)
                    Image(systemName: "chevron.right").padding(.trailing, 16)
                }
            }
            .buttonStyle(.plain)
        }
        let threats = ImageRenderer(content: bar)
        let assets = ImageRenderer(content: SummaryBar(counts: [
            ("Assets", 12), ("In Open Investigations", 5), ("High or Critical", 5), ("Seen This Week", 3)
        ]))
        for width in [1000, 1280, 1440] {
            let proposal = ProposedViewSize(width: CGFloat(width), height: nil)
            threats.proposedSize = proposal
            assets.proposedSize = proposal
            let withLink = try XCTUnwrap(threats.cgImage)
            let countsOnly = try XCTUnwrap(assets.cgImage)
            XCTAssertEqual(withLink.width, width)
            XCTAssertEqual(countsOnly.width, width)
            XCTAssertEqual(withLink.height, countsOnly.height)
        }
    }

    func testWideGraphKeepsRoomForCardsAndArrows() {
        let viewport = CGSize(width: 659, height: 400)
        let layout = ThreatGraphLayout(viewport: viewport, columns: 7, rows: 3)
        XCTAssertGreaterThan(layout.size.width, viewport.width)
        XCTAssertGreaterThanOrEqual(layout.nodeSize.width, 144)
        XCTAssertGreaterThanOrEqual(layout.columnStep - layout.nodeSize.width, 36)
        XCTAssertEqual(layout.size.height, viewport.height)
    }

    func testGraphExpandsOnlyWhereNeeded() {
        let viewport = CGSize(width: 940, height: 400)
        let compact = ThreatGraphLayout(viewport: viewport, columns: 3, rows: 3)
        XCTAssertEqual(compact.size, viewport)
        let tall = ThreatGraphLayout(viewport: viewport, columns: 3, rows: 8)
        XCTAssertEqual(tall.size.width, viewport.width)
        XCTAssertGreaterThan(tall.size.height, viewport.height)
    }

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
