// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Crypto
import Foundation
import Logging
import PushWire

/// An HTTP answer, without tying the logic to a server framework.
public struct PushHTTPResponse: Sendable, Equatable {
    public var status: Int
    public var body: Data

    init(status: Int, json: some Encodable) {
        self.status = status
        body = (try? JSONEncoder().encode(json)) ?? Data("{}".utf8)
    }
}

/// The endpoints. Push keeps no database: only rate-limit buckets, recent call IDs and revocations, in memory.
///
/// Rings are limited per address (an IPv4 address or an IPv6 /64) before the body is read; then, once
/// the request has proved itself, per Hub key, per Hub and phone, and per phone. A phone is its token
/// and APNs environment, not the key that registered it, so a token registered under many keys still
/// gets one allowance, and each Hub's share keeps one Hub from using up the phone's rings.
///
/// Alerts pass the same checks with limits of their own, so a busy bot never uses up a phone's calls.
///
/// Logs carry the route, the outcome, APNs' status and latency, and a short hash of the Hub key. Never
/// tokens, sealed tokens, grants, signatures, payloads or request bodies.
public actor PushService {
    private let sealer: TokenSealer
    private let sender: any VoIPSending
    private let limits: PushLimits
    private let logger: Logger
    private var addressRings: RateLimiter
    private var hubRings: RateLimiter
    private var hubDeviceRings: RateLimiter
    private var deviceRings: RateLimiter
    private var addressAlerts: RateLimiter
    private var hubDeviceAlerts: RateLimiter
    private var deviceAlerts: RateLimiter
    private var registrations: RateLimiter
    /// What phones said of Hubs they left, by both their keys.
    private var revocations: [String: Revocation] = [:]

    private struct Revocation {
        /// Grants that end by then no longer count; 0 once the phone is back.
        var end: Int64
        var signed: Int64
        /// Who counts it against their share: the phone, as `deviceKey` names it, and the address it came from.
        var phone: String, address: String
    }
    private var calls: CallMemory

    public init(sealer: TokenSealer, sender: any VoIPSending, limits: PushLimits = PushLimits(), logger: Logger) {
        self.sealer = sealer
        self.sender = sender
        self.limits = limits
        self.logger = logger
        let keys = limits.trackedKeys
        addressRings = RateLimiter(perMinute: limits.ringsPerAddressPerMinute, maxKeys: keys)
        hubRings = RateLimiter(perMinute: limits.ringsPerHubPerMinute, maxKeys: keys)
        hubDeviceRings = RateLimiter(perMinute: limits.ringsPerHubPerDevicePerMinute, maxKeys: keys)
        deviceRings = RateLimiter(perMinute: limits.ringsPerDevicePerMinute, maxKeys: keys)
        addressAlerts = RateLimiter(perMinute: limits.alertsPerAddressPerMinute, maxKeys: keys)
        hubDeviceAlerts = RateLimiter(perMinute: limits.alertsPerHubPerDevicePerHour / 60, burst: limits.alertBurstPerHubPerDevice, maxKeys: keys)
        deviceAlerts = RateLimiter(perMinute: limits.alertsPerDevicePerHour / 60, burst: limits.alertBurstPerDevice, maxKeys: keys)
        registrations = RateLimiter(perMinute: limits.registrationsPerAddressPerMinute, maxKeys: keys)
        calls = CallMemory(lifetime: limits.callMemory, maxKeys: keys)
    }

    // MARK: Register

    struct Failure: Codable { var error: String }

    /// `POST /v1/register`: checks the phone holds the key it names and seals its token to that key.
    /// `address` is the client's IP, as the Worker forwards it, for the per-address limit.
    public func register(_ body: Data, address: String, now: Date = Date()) -> PushHTTPResponse {
        let response = registerResponse(body, address: address, now: now)
        logger.info("register", metadata: ["status": "\(response.status)"])
        return response
    }

    private func registerResponse(_ body: Data, address: String, now: Date) -> PushHTTPResponse {
        guard registrations.allow(Self.clientAddress(address), now: now) else {
            return PushHTTPResponse(status: 429, json: Failure(error: "rateLimited"))
        }
        guard let registration = try? JSONDecoder().decode(PushRegistration.self, from: body),
              (1...limits.largestToken).contains(registration.token.count),
              registration.widgets != true || registration.alerts != true,
              (try? P256.Signing.PublicKey(x963Representation: registration.deviceKey)) != nil else {
            return PushHTTPResponse(status: 400, json: Failure(error: "malformed"))
        }
        guard isFresh(registration.timestamp, now: now) else {
            return PushHTTPResponse(status: 401, json: Failure(error: "staleRequest"))
        }
        guard registration.hasValidSignature else {
            return PushHTTPResponse(status: 401, json: Failure(error: "badSignature"))
        }
        var destination = SealedDestination(token: registration.token, environment: registration.environment,
                                            deviceKeyHash: Data(SHA256.hash(data: registration.deviceKey)),
                                            issuedAt: Int64(now.timeIntervalSince1970))
        destination.widgets = registration.widgets
        destination.alerts = registration.alerts
        guard let sealed = try? sealer.seal(destination) else {
            return PushHTTPResponse(status: 500, json: Failure(error: "sealFailed"))
        }
        return PushHTTPResponse(status: 200, json: PushRegistered(sealed: sealed))
    }

    // MARK: Ring

    /// `POST /v1/ring`: rings the phone a Hub's grant points at. First the sender's address must be under
    /// its limit, before the body is parsed or any key used. Then, in order: the token opens, the phone
    /// signed the grant, the registration is under 90 days old, the grant is current, the Hub it names
    /// signed the request, the request is fresh and new for this phone, and neither the Hub, the Hub's
    /// share of the phone, nor the phone is over its limit. `address` is the client's IP as the Worker
    /// forwards it.
    public func ring(_ body: Data, address: String, now: Date = Date()) async -> PushHTTPResponse {
        let started = ContinuousClock.now
        guard addressRings.allow(Self.clientAddress(address), now: now) else {
            return answer(.rateLimited, "addressLimit", status: 429, hub: nil, started: started)
        }
        guard let request = try? JSONDecoder().decode(PushRingRequest.self, from: body) else {
            return answer(.rejected, "malformed", status: 400, hub: nil, started: started)
        }
        let hub = Self.shortHash(request.grant.hubKey)
        guard (1...limits.longestRing).contains(request.secondsLeft), request.blob.count <= limits.largestBlob else {
            return answer(.rejected, "malformed", status: 400, hub: hub, started: started)
        }
        let destination: SealedDestination
        switch check(request.grant, alerts: false, signed: request.hasValidSignature, timestamp: request.timestamp, now: now) {
        case .success(let opened): destination = opened
        case .failure(let refusal): return answer(refusal.outcome, refusal.reason, status: refusal.status, hub: hub, started: started)
        }
        let seconds = Int64(now.timeIntervalSince1970)
        // A Hub rings each of a person's devices with the same call ID, so the memory is per device. A
        // device is its token, so registering one token under several keys gains no extra rings.
        let device = Self.deviceKey(destination)
        let call = device + "/" + request.callID.uuidString
        guard calls.remember(call, now: now) else {
            return answer(.duplicate, nil, status: 200, hub: hub, started: started)
        }
        // A Home Screen refresh must not spend the Hub's call allowance.
        let hubKey = (destination.widgets == true ? "widget/" : "") + request.grant.hubKey.base64EncodedString()
        let hubDevice = hubKey + "/" + device
        guard hubRings.allow(hubKey, now: now) else {
            calls.forget(call)
            return answer(.rateLimited, "hubLimit", status: 429, hub: hub, started: started)
        }
        guard hubDeviceRings.allow(hubDevice, now: now) else {
            calls.forget(call)
            hubRings.refund(hubKey)
            return answer(.rateLimited, "hubDeviceLimit", status: 429, hub: hub, started: started)
        }
        guard deviceRings.allow(device, now: now) else {
            calls.forget(call)
            hubRings.refund(hubKey)
            hubDeviceRings.refund(hubDevice)
            return answer(.rateLimited, "deviceLimit", status: 429, hub: hub, started: started)
        }

        let delivery: VoIPDelivery
        if destination.widgets == true {
            delivery = await sender.refreshWidgets(token: destination.token, environment: destination.environment)
        } else {
            let payload = PushCallPayload(callID: request.callID, expiresAt: seconds + Int64(request.secondsLeft),
                                          hub: PushCallPayload.hubHash(for: request.grant.hubKey), blob: request.blob)
            delivery = await sender.send(VoIPPush(token: destination.token, environment: destination.environment,
                                                   payload: payload))
        }
        switch delivery {
        case .sent:
            return answer(.sent, nil, status: 200, hub: hub, started: started, apns: 200)
        case .refused(let status, let reason) where Self.meansTokenGone(status: status, reason: reason):
            return answer(.unregistered, reason, status: 410, hub: hub, started: started, apns: status)
        case .refused(let status, let reason):
            // Nothing rang, so a retry may ring once APNs recovers, and this one does not count.
            calls.forget(call)
            hubRings.refund(hubKey)
            hubDeviceRings.refund(hubDevice)
            deviceRings.refund(device)
            return answer(.failed, reason, status: status >= 500 || status == 429 ? 503 : 502, hub: hub,
                          started: started, apns: status)
        case .unreachable:
            calls.forget(call)
            hubRings.refund(hubKey)
            hubDeviceRings.refund(hubDevice)
            deviceRings.refund(device)
            return answer(.failed, "apnsUnreachable", status: 503, hub: hub, started: started)
        }
    }

    private struct Refusal: Error {
        var outcome: PushRingResult.Outcome, reason: String, status: Int
    }

    /// Where a grant leads, once all of it holds for this kind of push, in the order `ring` names.
    private func check(_ grant: CallGrant, alerts: Bool, signed: @autoclosure () -> Bool, timestamp: Int64,
                       now: Date) -> Result<SealedDestination, Refusal> {
        func refuse(_ outcome: PushRingResult.Outcome, _ reason: String, _ status: Int) -> Result<SealedDestination, Refusal> {
            .failure(Refusal(outcome: outcome, reason: reason, status: status))
        }
        guard let destination = sealer.open(grant.sealed) else { return refuse(.rejected, "badSealedToken", 401) }
        guard (grant.alerts == true) == alerts, destination.widgets == grant.widgets, destination.alerts == grant.alerts,
              grant.hasValidSignature, Data(SHA256.hash(data: grant.deviceKey)) == destination.deviceKeyHash else {
            return refuse(.rejected, "badGrant", 401)
        }
        let seconds = Int64(now.timeIntervalSince1970)
        // Compared without subtracting from a value a client chose; Push wrote issuedAt itself.
        guard destination.issuedAt >= seconds - limits.oldestRegistration else {
            return refuse(.registrationExpired, "registrationExpired", 403)
        }
        guard grant.expiresAt > seconds else { return refuse(.grantExpired, "grantExpired", 403) }
        guard grant.expiresAt <= seconds + limits.longestGrant else { return refuse(.rejected, "grantTooLong", 403) }
        // The Hub drops a grant that ended, and this one did.
        if let note = revocations[Self.pairing(grant.deviceKey, grant.hubKey)], grant.expiresAt <= note.end {
            return refuse(.grantExpired, "revoked", 403)
        }
        guard signed() else { return refuse(.rejected, "badSignature", 401) }
        guard isFresh(timestamp, now: now) else { return refuse(.rejected, "staleRequest", 401) }
        return .success(destination)
    }

    // MARK: Alert

    /// `POST /v1/alert`: tells the phone a Hub's grant points at that something waits there. Checked as a ring is.
    public func alert(_ body: Data, address: String, now: Date = Date()) async -> PushHTTPResponse {
        let started = ContinuousClock.now
        func answer(_ outcome: PushRingResult.Outcome, _ reason: String?, status: Int, hub: String?, apns: Int? = nil) -> PushHTTPResponse {
            self.answer(outcome, reason, status: status, hub: hub, started: started, apns: apns, route: "alert")
        }
        guard addressAlerts.allow(Self.clientAddress(address), now: now) else {
            return answer(.rateLimited, "addressLimit", status: 429, hub: nil)
        }
        guard let request = try? JSONDecoder().decode(PushAlertRequest.self, from: body) else {
            return answer(.rejected, "malformed", status: 400, hub: nil)
        }
        let hub = Self.shortHash(request.grant.hubKey)
        guard (1...limits.longestAlert).contains(request.secondsLeft), request.blob.count <= limits.largestBlob,
              request.collapse.count == PushAlertRequest.collapseLength else {
            return answer(.rejected, "malformed", status: 400, hub: hub)
        }
        let destination: SealedDestination
        switch check(request.grant, alerts: true, signed: request.hasValidSignature, timestamp: request.timestamp, now: now) {
        case .success(let opened): destination = opened
        case .failure(let refusal): return answer(refusal.outcome, refusal.reason, status: refusal.status, hub: hub)
        }
        let device = Self.deviceKey(destination), id = "alert/" + device + "/" + request.id.uuidString
        guard calls.remember(id, now: now) else { return answer(.duplicate, nil, status: 200, hub: hub) }
        let hubDevice = request.grant.hubKey.base64EncodedString() + "/" + device
        guard hubDeviceAlerts.allow(hubDevice, now: now) else {
            calls.forget(id)
            return answer(.rateLimited, "hubDeviceLimit", status: 429, hub: hub)
        }
        guard deviceAlerts.allow(device, now: now) else {
            calls.forget(id)
            hubDeviceAlerts.refund(hubDevice)
            return answer(.rateLimited, "deviceLimit", status: 429, hub: hub)
        }
        let payload = PushAlertPayload(id: request.id, expiresAt: Int64(now.timeIntervalSince1970) + Int64(request.secondsLeft),
                                       hub: PushCallPayload.hubHash(for: request.grant.hubKey), blob: request.blob)
        let delivery = await sender.alert(AlertPush(token: destination.token, environment: destination.environment,
                                                    collapse: request.collapse, payload: payload))
        switch delivery {
        case .sent: return answer(.sent, nil, status: 200, hub: hub, apns: 200)
        case .refused(let status, let reason) where Self.meansTokenGone(status: status, reason: reason):
            return answer(.unregistered, reason, status: 410, hub: hub, apns: status)
        case .refused, .unreachable:
            // Nothing was shown, so a retry may be, and this one does not count.
            calls.forget(id)
            hubDeviceAlerts.refund(hubDevice)
            deviceAlerts.refund(device)
            guard case .refused(let status, let reason) = delivery else { return answer(.failed, "apnsUnreachable", status: 503, hub: hub) }
            return answer(.failed, reason, status: status >= 500 || status == 429 ? 503 : 502, hub: hub, apns: status)
        }
    }

    // MARK: Revoke

    /// `POST /v1/revoke`: a phone that left a Hub ends what it granted it, calls and widgets included, or is back and lifts
    /// that. A phone from before this sends none, and its grants count as they always did.
    ///
    /// Notes are kept in memory, like the limits. A restart, a second instance of Push, which a note would not reach, or a
    /// note dropped for room all mean that a Hub may get one push through: the phone knows it left that Hub, shows
    /// nothing of it and sends its note again, to whichever instance answers.
    public func revoke(_ body: Data, address: String, now: Date = Date()) -> PushHTTPResponse {
        let response = revokeResponse(body, address: Self.clientAddress(address), now: now)
        logger.info("revoke", metadata: ["status": "\(response.status)"])
        return response
    }

    private func revokeResponse(_ body: Data, address: String, now: Date) -> PushHTTPResponse {
        func refuse(_ status: Int, _ error: String) -> PushHTTPResponse { PushHTTPResponse(status: status, json: Failure(error: error)) }
        guard registrations.allow(address, now: now) else { return refuse(429, "rateLimited") }
        let seconds = Int64(now.timeIntervalSince1970)
        // The times are a client's: bounded before anything is added to them. An old note is sent again as it was signed.
        guard let note = try? JSONDecoder().decode(PushRevocation.self, from: body), note.timestamp >= 0,
              note.timestamp <= seconds + limits.clockSkew,
              note.expiresAt == 0 ? isFresh(note.timestamp, now: now)
                  : note.expiresAt > seconds && note.expiresAt <= note.timestamp + limits.longestGrant else {
            return refuse(400, "malformed")
        }
        guard let destination = sealer.open(note.sealed), note.hasValidSignature,
              Data(SHA256.hash(data: note.deviceKey)) == destination.deviceKeyHash else {
            return refuse(401, "badSignature")
        }
        let pairing = Self.pairing(note.deviceKey, note.hubKey), phone = Self.deviceKey(destination)
        if let known = revocations[pairing] {
            guard note.timestamp >= known.signed else { return refuse(409, "superseded") }
        } else {
            // None is needed once every grant signed before it has ended.
            revocations = revocations.filter { $0.value.signed + limits.longestGrant > seconds }
            guard note.expiresAt != 0 else { return PushHTTPResponse(status: 200, json: [String: String]()) }
            guard revocations.values.count(where: { $0.phone == phone }) < limits.revocationsPerDevice,
                  revocations.values.count(where: { $0.address == address }) < limits.revocationsPerAddress else {
                return refuse(429, "rateLimited")
            }
            if revocations.count >= limits.trackedKeys, let oldest = revocations.min(by: { $0.value.signed < $1.value.signed }) {
                revocations[oldest.key] = nil
            }
        }
        revocations[pairing] = Revocation(end: note.expiresAt, signed: note.timestamp, phone: phone, address: address)
        return PushHTTPResponse(status: 200, json: [String: String]())
    }

    private static func pairing(_ deviceKey: Data, _ hubKey: Data) -> String {
        Data(SHA256.hash(data: PushSigning.message("noodle-push-pairing-v1", [deviceKey, hubKey]))).base64EncodedString()
    }

    /// APNs' answers that mean this token will never ring again: 410, or a token APNs does not know for
    /// this topic and host. The Hub drops the grant and waits for the phone to register again.
    static func meansTokenGone(status: Int, reason: String?) -> Bool {
        status == 410 || (status == 400 && ["BadDeviceToken", "DeviceTokenNotForTopic"].contains(reason ?? ""))
    }

    private func answer(_ outcome: PushRingResult.Outcome, _ reason: String?, status: Int, hub: String?,
                        started: ContinuousClock.Instant, apns: Int? = nil, route: Logger.Message = "ring") -> PushHTTPResponse {
        let elapsed = ContinuousClock.now - started
        var metadata: Logger.Metadata = ["status": "\(status)", "outcome": "\(outcome.rawValue)",
                                         "ms": "\(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)"]
        if let hub { metadata["hub"] = "\(hub)" }
        if let apns { metadata["apns"] = "\(apns)" }
        if let reason { metadata["reason"] = "\(reason)" }
        logger.info(route, metadata: metadata)
        return PushHTTPResponse(status: status, json: PushRingResult(outcome: outcome, apnsStatus: apns, reason: reason))
    }

    private func isFresh(_ timestamp: Int64, now: Date) -> Bool {
        // Compared without subtracting, which a hostile timestamp could overflow.
        let seconds = Int64(now.timeIntervalSince1970)
        return (seconds - limits.clockSkew...seconds + limits.clockSkew).contains(timestamp)
    }

    /// The phone a sealed token rings, for its limits and call memory: SHA-256 over the APNs environment
    /// and the token, so one token counts once however many phone keys registered it.
    static func deviceKey(_ destination: SealedDestination) -> String {
        let bytes = PushSigning.message("noodle-push-device-v1", [Data(destination.environment.rawValue.utf8), destination.token])
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    /// The key an address is limited under: an IPv4 address as it is, an IPv6 address by its /64 (one
    /// subscriber's allocation, inside which addresses are free to change), and IPv4-mapped IPv6 as
    /// IPv4. Anything else stays as given, cut to 64 characters.
    static func clientAddress(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if let bytes = ipv4(Substring(text)) { return bytes.map { String($0) }.joined(separator: ".") }
        if let groups = ipv6(text) {
            if groups[0..<5].allSatisfy({ $0 == 0 }), groups[5] == 0xFFFF {
                return [groups[6] >> 8, groups[6] & 0xFF, groups[7] >> 8, groups[7] & 0xFF].map { String($0) }
                    .joined(separator: ".")
            }
            return groups[0..<4].map { String($0, radix: 16) }.joined(separator: ":") + "::/64"
        }
        return String(text.prefix(64))
    }

    private static func ipv4(_ text: Substring) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard (1...3).contains(part.count), part.allSatisfy({ ("0"..."9").contains($0) }),
                  let byte = UInt8(part) else { return nil }
            bytes.append(byte)
        }
        return bytes
    }

    /// The eight groups of an IPv6 address in text form, with `::`, a trailing dotted IPv4 part and a
    /// `%zone` allowed.
    private static func ipv6(_ address: String) -> [UInt16]? {
        var text = Substring(address)
        if let zone = text.firstIndex(of: "%") { text = text[..<zone] }
        guard text.contains(":") else { return nil }

        func groups(_ part: Substring) -> [UInt16]? {
            if part.isEmpty { return [] }
            let pieces = part.split(separator: ":", omittingEmptySubsequences: false)
            var result: [UInt16] = []
            for (index, piece) in pieces.enumerated() {
                if index == pieces.count - 1, piece.contains(".") {
                    guard let bytes = ipv4(piece) else { return nil }
                    result += [UInt16(bytes[0]) << 8 | UInt16(bytes[1]), UInt16(bytes[2]) << 8 | UInt16(bytes[3])]
                } else {
                    guard (1...4).contains(piece.count), piece.allSatisfy(\.isHexDigit),
                          let group = UInt16(piece, radix: 16) else { return nil }
                    result.append(group)
                }
            }
            return result
        }

        guard let gap = text.range(of: "::") else {
            guard let all = groups(text), all.count == 8 else { return nil }
            return all
        }
        let rest = text[gap.upperBound...]
        guard !rest.contains("::"), let left = groups(text[..<gap.lowerBound]), let right = groups(rest),
              left.count + right.count <= 7 else { return nil }
        return left + Array(repeating: 0, count: 8 - left.count - right.count) + right
    }

    /// Enough of a key's hash to tell Hubs apart in logs, not enough to matter.
    static func shortHash(_ key: Data) -> String {
        SHA256.hash(data: key).prefix(4).map { byte in
            let digits = Array("0123456789abcdef")
            return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
        }.joined()
    }
}
