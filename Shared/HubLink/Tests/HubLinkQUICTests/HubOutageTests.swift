// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Testing

struct HubOutageTests {
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func alreadyAwayIsOnlyShownInsideItsChats() {
        var hub = HubOutage()
        #expect(hub.offlineSince == nil)
        #expect(!hub.isOffline)
        hub.observe(connected: false, at: at(1))
        #expect(hub.isOffline)
        hub.observe(connected: false, at: at(15))
        #expect(hub.isOffline)
        #expect(hub.offlineSince == nil)
        #expect(!hub.showsBanner)
        #expect(hub.nextChange == nil)
        hub.observe(connected: true, at: at(20))
        #expect(!hub.isOffline)
        #expect(hub.offlineSince == nil)
        hub.observe(connected: false, at: at(40))
        hub.advance(to: at(43))
        #expect(hub.showsBanner)
    }

    @Test func recentLossWaitsThenExpiresEvenWhileRetrying() {
        var hub = HubOutage()
        hub.observe(connected: true, at: at(0))
        hub.observe(connected: false, at: at(10))
        hub.observe(connected: false, at: at(12))
        #expect(!hub.showsBanner)
        #expect(hub.offlineSince == nil)
        #expect(!hub.isOffline)
        #expect(hub.nextChange == at(13))
        hub.advance(to: at(13))
        #expect(hub.showsBanner)
        #expect(hub.isOffline)
        #expect(hub.offlineSince == at(10))
        #expect(hub.nextChange == at(610))
        hub.observe(connected: false, at: at(609))
        #expect(hub.showsBanner)
        hub.advance(to: at(610))
        #expect(hub.offlineSince == at(10))
        #expect(!hub.showsBanner)
        #expect(hub.nextChange == nil)
    }

    @Test func aMomentaryLossIsSilent() {
        var hub = HubOutage()
        hub.observe(connected: true, at: at(0))
        hub.observe(connected: false, at: at(10))
        #expect(hub.offlineSince == nil)
        #expect(!hub.isOffline)
        hub.observe(connected: true, at: at(11))
        hub.observe(connected: false, at: at(12))
        hub.advance(to: at(13))
        #expect(!hub.showsBanner)
        #expect(!hub.isOffline)
        #expect(hub.offlineSince == nil)
        hub.advance(to: at(15))
        #expect(hub.isOffline)
        #expect(hub.offlineSince == at(12))
    }

    @Test func unstableReturnHoldsTheBannerAndDoesNotUndoDismissal() {
        var hub = HubOutage()
        hub.observe(connected: true, at: at(0))
        hub.observe(connected: false, at: at(1))
        hub.advance(to: at(4))
        for second in [5, 9, 13] {
            hub.observe(connected: true, at: at(Double(second)))
            #expect(hub.showsBanner)
            #expect(hub.isOffline)
            hub.observe(connected: false, at: at(Double(second + 2)))
            #expect(hub.showsBanner)
        }
        hub.dismiss()
        #expect(!hub.showsBanner)
        #expect(hub.offlineSince == at(1))
        hub.observe(connected: true, at: at(20))
        hub.observe(connected: false, at: at(22))
        hub.advance(to: at(25))
        #expect(!hub.showsBanner)
        hub.observe(connected: true, at: at(26))
        #expect(hub.nextChange == at(31))
        hub.advance(to: at(31))
        #expect(!hub.isOffline)
        #expect(hub.nextChange == nil)
        hub.observe(connected: false, at: at(32))
        hub.advance(to: at(35))
        #expect(hub.showsBanner)
        #expect(hub.offlineSince == at(32))
    }

    @Test func threeLossesBecomeOneNoticeAndDismissOnlyThoseHubs() {
        var hubs = Array(repeating: HubOutage(), count: 4)
        for i in hubs.indices {
            hubs[i].observe(connected: true, at: at(0))
            hubs[i].observe(connected: false, at: at(i < 3 ? 1 : 3))
            hubs[i].advance(to: at(4))
        }
        let visible = hubs.indices.filter { hubs[$0].showsBanner }
        #expect(visible == [0, 1, 2])
        #expect(HubOutage.summarize(visible.count))
        for index in visible { hubs[index].dismiss() }
        for i in hubs.indices { hubs[i].advance(to: at(6)) }
        #expect(hubs.indices.filter { hubs[$0].showsBanner } == [3])
        #expect(hubs.allSatisfy { $0.offlineSince != nil })
    }

    @Test func noMoreThanTwoNamedRows() {
        for count in 0...10 {
            #expect(HubOutage.summarize(count) == (count >= 3))
        }
    }
}
