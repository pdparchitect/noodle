// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Testing
@testable import NoodleWindowsApp

@MainActor struct HubConnectionDetailsTests {
    private let home = LinkEndpoint(host: "192.168.1.20", port: 38_415), tailnet = LinkEndpoint(host: "100.101.1.2", port: 38_415)

    /// The advice follows how the PC is connected now. Only one with no way out and no address is called offline, and a
    /// Hub on this PC needs no network.
    @Test func adviceFollowsThisPCsConnection() {
        func advice(_ endpoints: [LinkEndpoint], _ kind: HubRouteHistory.Network, _ addresses: [String]) -> [String] {
            HubConnectionDetails.advice(for: endpoints, on: .thisPC(reaching: endpoints, kind: kind,
                interfaces: addresses.map { LinkInterfaceAddress(interface: "Ethernet", address: $0) }))
        }
        let alone = ["127.0.0.1", "169.254.10.2", "fe80::1"], offline = ["This PC is offline. Connect it to a network."]
        let sameNetwork = "Make sure this PC is on the same network as the computer your Hub runs on."
        let awake = "Make sure the computer your Hub runs on is awake and its Hub is running."
        let guess = [sameNetwork, "Away from that network? Connect Tailscale.", awake]
        #expect(advice([home, tailnet], .unknown, alone) == offline)
        #expect(advice([home, tailnet], .unknown, alone + ["192.168.1.7"]) == guess)
        #expect(advice([home, tailnet], .wired, alone) == guess)
        #expect(advice([home, tailnet], .wifi, ["192.168.1.7", "100.90.1.1"]) == [awake])
        #expect(advice([home, LinkEndpoint(host: "127.0.0.1", port: 38_415)], .unknown, alone) == [sameNetwork, awake])
    }

    /// This PC's own state can be read, whatever it is connected with.
    @Test func thisPCsConnectionIsRead() {
        let here = LinkEndpoint(host: "127.0.0.1", port: 38_415)
        #expect(HubTroubleshooting.Device.thisPC(reaching: [here]).isOnline)
        _ = HubTroubleshooting.Device.thisPC(reaching: [home])
    }
}
