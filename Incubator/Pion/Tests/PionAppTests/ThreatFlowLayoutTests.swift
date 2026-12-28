// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import PionCore
import SwiftUI
import XCTest

final class ThreatFlowLayoutTests: XCTestCase {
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

    /// Portal reaches Orders and Billing through Gateway: two threats share the first link.
    private func flow() throws -> ThreatModel.Flow {
        let agent = CaseActor.agent(UUID()), now = Date()
        var record = CaseRecord()
        let ids = ["Portal", "Gateway", "Orders", "Billing"].map { record.record(entity: .service, name: $0, detail: nil, by: agent, at: now).id }
        _ = try record.record(link: ids[0], to: ids[1], how: "Calls", evidence: [], by: agent, at: now)
        _ = try record.record(link: ids[1], to: ids[2], how: "Writes", evidence: [], by: agent, at: now)
        _ = try record.record(link: ids[1], to: ids[3], how: "Charges", evidence: [], by: agent, at: now)
        _ = try record.record(mark: ids[0], entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: agent, at: now)
        _ = try record.record(mark: ids[2], entryPoint: nil, exposure: nil, target: .high, why: "Orders", by: agent, at: now)
        _ = try record.record(mark: ids[3], entryPoint: nil, exposure: nil, target: .critical, why: "Money", by: agent, at: now)
        let investigation = Investigation(id: UUID(), number: 1, title: "Shop", objective: "", severity: .high, champion: "Ada",
                                          status: .open, openedAt: now)
        let model = ThreatModel(cases: [(investigation, record)])
        return ThreatModel.Flow(model.threats, in: model)
    }

    /// Each band is as thick as its threats, and the bands leaving or reaching an asset sit side by side, never over each other.
    func testBandsStackAtEachAssetAsThickAsTheirThreats() throws {
        let flow = try flow()
        let layout = ThreatFlowLayout(flow, viewport: CGSize(width: 1000, height: 500))
        XCTAssertEqual(layout.size, CGSize(width: 1000, height: 500))
        for band in flow.bands {
            let span = try XCTUnwrap(layout.spans[band.id])
            XCTAssertEqual(span.from.upperBound - span.from.lowerBound, CGFloat(band.threats.count) * layout.unit, accuracy: 0.001)
            XCTAssertEqual(span.to.upperBound - span.to.lowerBound, CGFloat(band.threats.count) * layout.unit, accuracy: 0.001)
            XCTAssertTrue(try XCTUnwrap(layout.ribbons[band.id]).contains(try XCTUnwrap(layout.middles[band.id])))
        }
        let leaving = flow.outgoing("service:gateway").compactMap { layout.spans[$0.id]?.from }
        XCTAssertEqual(leaving.count, 2)
        XCTAssertEqual(leaving[0].upperBound, leaving[1].lowerBound, accuracy: 0.001)
        let gateway = try XCTUnwrap(layout.frames["service:gateway"])
        XCTAssertEqual((leaving[0].lowerBound + leaving[1].upperBound) / 2, gateway.midY, accuracy: 0.001)
        XCTAssertEqual(layout.frames["service:portal"]?.minX, ThreatFlowLayout.margin)
        XCTAssertEqual(try XCTUnwrap(layout.frames["service:billing"]).maxX, 1000 - ThreatFlowLayout.margin, accuracy: 0.001)
    }

    /// A card or bar reaches past the bands meeting it by at least its corner, so a band's square end always meets a straight edge.
    func testAssetsAreTallerThanTheirBands() throws {
        let flow = try flow()
        for viewport in [CGSize(width: 1000, height: 500), CGSize(width: 1000, height: 60)] {
            let layout = ThreatFlowLayout(flow, viewport: viewport)
            for band in flow.bands {
                let span = try XCTUnwrap(layout.spans[band.id])
                for (id, ends) in [(band.connection.from, span.from), (band.connection.to, span.to)] {
                    let frame = try XCTUnwrap(layout.frames[id])
                    let card = flow.columns.first!.contains { $0.id == id } || flow.columns.last!.contains { $0.id == id }
                    let room = card ? ThreatFlowLayout.cardCorner : ThreatFlowLayout.barCorner
                    XCTAssertGreaterThanOrEqual(ends.lowerBound - frame.minY, room - 0.001, id)
                    XCTAssertGreaterThanOrEqual(frame.maxY - ends.upperBound, room - 0.001, id)
                }
            }
        }
    }

    /// Bands thin to fit the window, and only past the thinnest the flow grows taller and scrolls.
    func testTheFlowThinsBeforeItGrows() throws {
        let flow = try flow()
        let roomy = ThreatFlowLayout(flow, viewport: CGSize(width: 1000, height: 500))
        let tight = ThreatFlowLayout(flow, viewport: CGSize(width: 1000, height: 150))
        XCTAssertLessThan(tight.unit, roomy.unit)
        let cramped = ThreatFlowLayout(flow, viewport: CGSize(width: 1000, height: 60))
        XCTAssertEqual(cramped.unit, ThreatFlowLayout.thinnest)
        XCTAssertGreaterThan(cramped.size.height, 60)
    }
}
