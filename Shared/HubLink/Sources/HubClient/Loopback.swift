// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

extension HubList {
    /// Joins the Hub an invitation names, trying this computer's loopback first, for a Hub on the same computer: the
    /// invitation lists only the Hub's network addresses, which change with the network. Loopback is kept for the Hub
    /// only when the join reached it that way, so a Hub elsewhere is never tried on this computer.
    public func joinTryingLoopback(_ invitationText: String) async {
        guard let invitation = try? LinkInvitation(text: invitationText) else { return await join(invitationText) }
        let loopback = Self.loopback(for: invitation)
        await join(invitationText, deviceEndpoints: [loopback])
        guard let pairing = memberships.hubs.first(where: { $0.hub?.key == invitation.hubKey }),
              pairing.endpoint != loopback, pairing.hub?.deviceEndpoints.isEmpty == false else { return }
        try? pairing.setDeviceEndpoints([])
    }

    /// This computer's loopback at the port the invitation's Hub listens on. Never put into an invitation.
    static func loopback(for invitation: LinkInvitation) -> LinkEndpoint {
        LinkEndpoint(host: "127.0.0.1", port: invitation.endpoints.first?.port ?? LinkEndpoint.defaultPort)
    }
}
