// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import XCTest

/// Whoever runs a Hub can leave computers, browsers or noodlets out, for everyone or for the people on a plan, and bring them
/// back, without losing what else they set for them.
@MainActor final class HubOffersTests: XCTestCase {
    func testAPlanOrTheWholeHubCanLeaveOutComputersBrowsersAndNoodlets() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-offers-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let access = HubAccess(url: url)
        let ada = try access.addUser(named: "Ada")
        let bot = UUID()
        access.setOwner(ada, ofBot: bot)
        for (offer, many) in [(HubOffer.computers, "computers"), (.browsers, "browsers"), (.noodlets, "noodlets")] {
            XCTAssertTrue(access.offers(offer, to: ada), "\(many): offered until someone decides otherwise")
            XCTAssertNoThrow(try access.checkOffers(offer, to: ada))
            access.setOffers(offer, false, in: access.plans[0])
            XCTAssertFalse(access.offers(offer, to: ada), many)
            XCTAssertFalse(access.offers(offer, toBot: bot), "\(many): nor to her bots")
            XCTAssertFalse(HubAccess(url: url).offers(offer, to: ada), "\(many): kept")
            XCTAssertThrowsError(try access.checkOffers(offer, to: ada)) {
                XCTAssertEqual($0.localizedDescription, "Your plan does not include \(many).")
            }
            access.setOffers(offer, true, in: access.plans[0])
            access.setOffers(offer, false)
            XCTAssertFalse(access.offers(offer, to: ada), "\(many): the plan includes them and the Hub does not")
            XCTAssertFalse(HubAccess(url: url).offers(offer, to: ada), "\(many): kept")
            XCTAssertThrowsError(try access.checkOffers(offer, to: ada)) {
                XCTAssertEqual($0.localizedDescription, "This Noodle Hub doesn’t offer \(many) right now.")
            }
            access.setOffers(offer, true)
            XCTAssertTrue(access.offers(offer, to: ada), many)
        }
        access.setOffers(.noodlets, false, in: access.plans[0])
        XCTAssertFalse(access.streamsNoodlets(for: ada), "Without noodlets there is nothing to run on the Hub")

        let family = try access.addPlan(named: "Family")
        access.setOffers(.computers, false, in: family)
        access.setOffers(.browsers, false, in: family)
        let copy = try access.duplicate(family)
        XCTAssertFalse(copy.offersComputers)
        XCTAssertFalse(copy.offersBrowsers)
        XCTAssertTrue(copy.offersNoodlets)
        let old = #"{"id":"00000000-0000-0000-0000-00000000000A","name":"Family","harnesses":[]}"#
        let plan = try JSONDecoder().decode(HubPlan.self, from: Data(old.utf8))
        XCTAssertTrue(plan.offersComputers && plan.offersBrowsers && plan.offersNoodlets, "Plans from before include them all")
    }

    func testThePersonalMacsOwnerKeepsEverything() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-offers-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let access = HubAccess(url: url, personal: true)
        access.setOffers(.computers, false, in: access.plans[0])
        access.setOffers(.noodlets, false)
        access.setOffers(.browsers, false)
        XCTAssertTrue(access.offers(.computers, to: access.users[0]))
        XCTAssertTrue(access.offers(.browsers, to: access.users[0]))
        XCTAssertTrue(access.offers(.noodlets, to: access.users[0]))
    }
}
