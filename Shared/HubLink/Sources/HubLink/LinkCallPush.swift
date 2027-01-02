// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import PushWire

extension HubPairing {
    /// The phone's VoIP or widget token for Noodle Push, signed with the key this device paired with this Hub. Each
    /// Hub gets a token sealed for its own key, so Hubs still cannot tell they share a device.
    public func pushRegistration(token: Data, environment: PushAPNsEnvironment, widgets: Bool = false, alerts: Bool = false, now: Date = Date()) throws -> PushRegistration {
        try PushRegistration.signed(token: token, environment: environment, timestamp: Int64(now.timeIntervalSince1970),
                                    widgets: widgets, alerts: alerts, by: identity().privateKey)
    }

    /// Lets this Hub ring the phone or request widget refreshes through Noodle Push until `expiresAt`, with the token Push sealed for
    /// `pushRegistration`.
    public func callGrant(sealed: Data, expiresAt: Date, widgets: Bool = false, alerts: Bool = false) throws -> CallGrant {
        guard let hub else { throw LinkError("This device has not joined a Noodle Hub.") }
        return try CallGrant.signed(sealed: sealed, hubKey: hub.key.x963, expiresAt: Int64(expiresAt.timeIntervalSince1970),
                                    widgets: widgets, alerts: alerts, by: identity().privateKey)
    }

    /// The note for Noodle Push that ends every grant this device gave this Hub, to sign before leaving it, as the key goes
    /// with it; or, joined again under the same key, with `back` the one that lifts it. `sealed` is any token Push sealed
    /// for this Hub. The device keeps the note until it ends and posts it again if the Hub still reaches it.
    public func pushRevocation(sealed: Data, back: Bool = false, now: Date = Date()) throws -> PushRevocation {
        guard let hub else { throw LinkError("This device has not joined a Noodle Hub.") }
        return try PushRevocation.signed(sealed: sealed, hubKey: hub.key.x963,
                                         expiresAt: back ? 0 : Int64(now.addingTimeInterval(LinkCallPush.grantLifetime).timeIntervalSince1970),
                                         timestamp: Int64(now.timeIntervalSince1970), by: identity().privateKey)
    }

    private struct WidgetHub: Codable {
        var key: LinkPublicKey
        var endpoints: [LinkEndpoint]
    }

    /// Only the app calls this. Inside the existing App Group, folder separation is a code
    /// convention, not an OS boundary. The Hub enforces the widget key’s read-only scope.
    public func setWidgetAccess(enabled: Bool, grant: CallGrant?, directory folder: URL) async throws {
        guard let hub else { throw LinkError("This device has not joined a Noodle Hub.") }
        let url = folder.appendingPathComponent("widget.json")
        if !enabled {
            try? FileManager.default.removeItem(at: url)
            _ = try await request(.widgetAccess(key: nil, proof: nil, grant: nil))
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let reader = try LinkIdentity.loadOrCreate(at: folder.appendingPathComponent("widget.key"))
        let proof = try reader.joinProof(for: identity().publicKey)
        _ = try await request(.widgetAccess(key: reader.publicKey, proof: proof, grant: grant))
        guard self.hub?.key == hub.key else { throw CancellationError() }
        let info = WidgetHub(key: hub.key, endpoints: hub.reachableEndpoints)
        try JSONEncoder().encode(info).write(to: url, options: .atomic)
    }

    /// Reads the widget's folder alone, never the phone's pairing. A failed refresh must not
    /// replace the last good snapshot or move its timestamp forward.
    public static func widgetBots(in folder: URL) async throws -> [LinkWidgetBot] {
        let url = folder.appendingPathComponent("widget.json")
        let hub = try JSONDecoder().decode(WidgetHub.self, from: Data(contentsOf: url))
        let reader = try LinkIdentity.loadOrCreate(at: folder.appendingPathComponent("widget.key"))
        let (data, _) = try await LinkClient.exchange(try LinkProtocol.encode(LinkRequest.widgetBots), identity: reader,
                                                       hubKey: hub.key, endpoints: try allowed(hub.endpoints),
                                                       timeout: .seconds(3), answerWait: .seconds(4))
        switch try LinkProtocol.decodeResponse(data) {
        case .widgetBots(let bots): return bots
        case .failure(let reason): throw LinkError(reason)
        default: throw LinkError("The Hub sent an unexpected answer.")
        }
    }
}
