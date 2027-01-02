// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Crypto
import Foundation
@testable import PushCore
import PushWire
import XCTest

final class PushServiceTests: XCTestCase {
    func testWidgetTokenAndGrantAreBoundToWidgetDelivery() async throws {
        let f = Fixture()
        var registration = try PushRegistration.signed(token: f.token, environment: .sandbox, timestamp: f.seconds,
                                                        widgets: true, by: f.phone)
        let response = await f.service.register(try JSONEncoder().encode(registration), address: f.address, now: f.now)
        let sealed = try JSONDecoder().decode(PushRegistered.self, from: response.body).sealed
        registration.widgets = nil
        XCTAssertFalse(registration.hasValidSignature)
        var grant = try CallGrant.signed(sealed: sealed, hubKey: f.hub.publicKey.x963Representation,
                                         expiresAt: f.seconds + 60, widgets: true, by: f.phone)
        let sent = await f.service.ring(try f.ring(grant), address: f.address, now: f.now)
        XCTAssertEqual(sent.status, 200)
        grant.widgets = nil
        XCTAssertFalse(grant.hasValidSignature)
        let wrong = await f.service.ring(try f.ring(f.grant(sealed: sealed)), address: f.address, now: f.now)
        XCTAssertEqual(wrong.status, 401)
        let tokens = await f.sender.widgets, rings = await f.sender.pushes
        XCTAssertEqual(tokens, [f.token])
        XCTAssertTrue(rings.isEmpty)
    }

    func testWidgetHeadersAndOnlyContentChanged() async throws {
        let client = MockAPNsClient()
        let sender = APNsVoIPSender(topic: "test.mobile.voip", clients: [.sandbox: client], timeout: .seconds(1))
        let result = await sender.refreshWidgets(token: Data([0xab]), environment: .sandbox)
        XCTAssertEqual(result, .sent)
        let sent = try XCTUnwrap(client.sent.first)
        XCTAssertEqual(sent.headers["apns-push-type"], "widgets")
        XCTAssertEqual(sent.headers["apns-topic"], "test.mobile.push-type.widgets")
        XCTAssertEqual(sent.headers["apns-priority"], "5")
        XCTAssertEqual(sent.body as? [String: [String: Bool]], ["aps": ["content-changed": true]])
    }

    // MARK: Register

    func testRegisteringSealsTheTokenToThePhonesKey() async throws {
        let f = Fixture()
        let body = try JSONEncoder().encode(PushRegistration.signed(token: f.token, environment: .sandbox,
                                                                    timestamp: f.seconds, by: f.phone))
        let response = await f.service.register(body, address: "192.0.2.1", now: f.now)
        XCTAssertEqual(response.status, 200)
        let sealed = try JSONDecoder().decode(PushRegistered.self, from: response.body).sealed
        let destination = try XCTUnwrap(TokenSealer(key: f.sealKey).open(sealed))
        XCTAssertEqual(destination.token, f.token)
        XCTAssertEqual(destination.environment, .sandbox)
        XCTAssertEqual(destination.deviceKeyHash, Data(SHA256.hash(data: f.phone.publicKey.x963Representation)))
        XCTAssertEqual(destination.issuedAt, f.seconds)
    }

    func testRegisteringRefusesForgedStaleMalformedAndTooFrequentRequests() async throws {
        var limits = PushLimits()
        limits.registrationsPerAddressPerMinute = 3
        let f = Fixture(limits: limits)
        var forged = try PushRegistration.signed(token: f.token, environment: .production, timestamp: f.seconds, by: f.phone)
        forged.deviceKey = P256.Signing.PrivateKey().publicKey.x963Representation
        let stale = try PushRegistration.signed(token: f.token, environment: .production, timestamp: f.seconds - 61, by: f.phone)

        let forgedResponse = await f.service.register(try JSONEncoder().encode(forged), address: "a", now: f.now)
        let staleResponse = await f.service.register(try JSONEncoder().encode(stale), address: "a", now: f.now)
        let malformed = await f.service.register(Data("{}".utf8), address: "a", now: f.now)
        XCTAssertEqual([forgedResponse.status, staleResponse.status, malformed.status], [401, 401, 400])

        let fresh = try JSONEncoder().encode(PushRegistration.signed(token: f.token, environment: .production,
                                                                     timestamp: f.seconds, by: f.phone))
        let limited = await f.service.register(fresh, address: "a", now: f.now)
        let elsewhere = await f.service.register(fresh, address: "b", now: f.now)
        XCTAssertEqual(limited.status, 429, "The address used its three registrations")
        XCTAssertEqual(elsewhere.status, 200)
    }

    // MARK: Ring

    func testAValidRingSendsTheCallToTheSealedTokenAndHost() async throws {
        let f = Fixture()
        let callID = UUID()
        let response = await f.service.ring(try f.ring(f.grant(sealed: f.sealed(environment: .sandbox)), callID: callID),
                                            address: f.address, now: f.now)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(try f.result(response), PushRingResult(outcome: .sent, apnsStatus: 200))
        let pushes = await f.sender.pushes
        let hubHash = Data(SHA256.hash(data: f.hub.publicKey.x963Representation))
        XCTAssertEqual(pushes, [VoIPPush(token: f.token, environment: .sandbox,
                                         payload: PushCallPayload(callID: callID, expiresAt: f.seconds + 45, hub: hubHash,
                                                                  blob: Data("encrypted caller".utf8)))],
                       "The payload names the ringing Hub, so the phone can end calls from Hubs it does not know")
    }

    func testGrantsAreCheckedForSignatureExpiryAndHub() async throws {
        let f = Fixture()
        let otherPhone = P256.Signing.PrivateKey()
        let otherHub = P256.Signing.PrivateKey()
        var tampered = try f.grant()
        tampered.expiresAt += 1

        let cases: [(String, Data, Int, PushRingResult.Outcome, String)] = [
            ("expired", try f.ring(f.grant(expiresIn: -1)), 403, .grantExpired, "grantExpired"),
            ("too long", try f.ring(f.grant(expiresIn: 40 * 86_400)), 403, .rejected, "grantTooLong"),
            ("over 15 days", try f.ring(f.grant(expiresIn: 15 * 86_400 + 1)), 403, .rejected, "grantTooLong"),
            ("wrong hub", try f.ring(f.grant(), signer: otherHub), 401, .rejected, "badSignature"),
            ("granted to another hub", try f.ring(f.grant(hub: otherHub)), 401, .rejected, "badSignature"),
            ("bad grant signature", try f.ring(tampered), 401, .rejected, "badGrant"),
            ("another phone's token", try f.ring(f.grant(by: otherPhone)), 401, .rejected, "badGrant"),
            ("unsealed token", try f.ring(f.grant(sealed: Data("forged".utf8))), 401, .rejected, "badSealedToken"),
            ("stale", try f.ring(skew: -61), 401, .rejected, "staleRequest"),
            ("from the future", try f.ring(skew: 61), 401, .rejected, "staleRequest"),
            ("rings too long", try f.ring(secondsLeft: 301), 400, .rejected, "malformed"),
            ("not a request", Data("[]".utf8), 400, .rejected, "malformed"),
        ]
        for (name, body, status, outcome, reason) in cases {
            let response = await f.service.ring(body, address: f.address, now: f.now)
            XCTAssertEqual(response.status, status, name)
            XCTAssertEqual(try f.result(response).outcome, outcome, name)
            XCTAssertEqual(try f.result(response).reason, reason, name)
        }
        let pushes = await f.sender.pushes
        XCTAssertTrue(pushes.isEmpty)
        let edge = await f.service.ring(try f.ring(skew: 60), address: f.address, now: f.now)
        XCTAssertEqual(edge.status, 200, "Up to a minute of clock difference is fine")
        let fifteenDays = await f.service.ring(try f.ring(f.grant(expiresIn: 15 * 86_400)), address: f.address, now: f.now)
        XCTAssertEqual(fifteenDays.status, 200, "A 15-day grant is the longest Push accepts")
    }

    func testARegistrationOlderThan90DaysAsksForANewOne() async throws {
        let f = Fixture()
        let old = await f.service.ring(try f.ring(f.grant(sealed: f.sealed(issuedAt: f.seconds - 90 * 86_400 - 1))),
                                       address: f.address, now: f.now)
        XCTAssertEqual(old.status, 403)
        XCTAssertEqual(try f.result(old), PushRingResult(outcome: .registrationExpired, reason: "registrationExpired"))
        let pushes = await f.sender.pushes
        XCTAssertTrue(pushes.isEmpty)

        let current = await f.service.ring(try f.ring(f.grant(sealed: f.sealed(issuedAt: f.seconds - 90 * 86_400))),
                                           address: f.address, now: f.now)
        XCTAssertEqual(current.status, 200, "A 90-day-old registration still rings")
    }

    func testRingsAreLimitedPerAddressBeforeAnyParsingOrCryptography() async throws {
        var limits = PushLimits()
        limits.ringsPerAddressPerMinute = 2
        let f = Fixture(limits: limits)
        // Garbage costs the sender its rings too: the address is limited before the body is even read.
        for _ in 0..<2 {
            let garbage = await f.service.ring(Data("not json".utf8), address: "2001:db8:1:2::1", now: f.now)
            XCTAssertEqual(garbage.status, 400)
        }
        let limited = await f.service.ring(try f.ring(), address: "2001:db8:1:2:ffff:ffff:ffff:9", now: f.now)
        XCTAssertEqual(limited.status, 429, "One IPv6 /64 is one address")
        XCTAssertEqual(try f.result(limited), PushRingResult(outcome: .rateLimited, reason: "addressLimit"))
        let forged = await f.service.ring(try f.ring(f.grant(sealed: Data("forged".utf8))), address: "2001:db8:1:2::1",
                                          now: f.now)
        XCTAssertEqual(try f.result(forged).reason, "addressLimit", "Limited before the sealed token is opened")
        let pushes = await f.sender.pushes
        XCTAssertTrue(pushes.isEmpty)

        let otherPrefix = await f.service.ring(try f.ring(), address: "2001:db8:1:3::1", now: f.now)
        XCTAssertEqual(otherPrefix.status, 200)
        let otherAddress = await f.service.ring(try f.ring(), address: "192.0.2.10", now: f.now)
        XCTAssertEqual(otherAddress.status, 200)
    }

    func testAddressesAreLimitedAsIPv4AddressesOrIPv6Prefixes() {
        XCTAssertEqual(PushService.clientAddress("192.0.2.1"), "192.0.2.1")
        XCTAssertEqual(PushService.clientAddress("2001:db8:a:b:c:d:e:f"), "2001:db8:a:b::/64")
        XCTAssertEqual(PushService.clientAddress("2001:DB8:A:B::1"), "2001:db8:a:b::/64")
        XCTAssertEqual(PushService.clientAddress("2001:db8::"), "2001:db8:0:0::/64")
        XCTAssertEqual(PushService.clientAddress("::1"), "0:0:0:0::/64")
        XCTAssertEqual(PushService.clientAddress("fe80::1%en0"), "fe80:0:0:0::/64")
        XCTAssertEqual(PushService.clientAddress("::ffff:192.0.2.1"), "192.0.2.1", "IPv4-mapped is IPv4")
        XCTAssertEqual(PushService.clientAddress("2001:db8:a:b:c:d:192.0.2.1"), "2001:db8:a:b::/64")
        XCTAssertEqual(PushService.clientAddress("unknown"), "unknown")
        XCTAssertEqual(PushService.clientAddress("2001:db8:::1"), "2001:db8:::1", "Not an address: kept as given")
        XCTAssertEqual(PushService.clientAddress(String(repeating: "x", count: 500)).count, 64, "and kept short")
    }

    func testRegistrationsAreLimitedPerIPv6Prefix() async throws {
        var limits = PushLimits()
        limits.registrationsPerAddressPerMinute = 1
        let f = Fixture(limits: limits)
        let body = try JSONEncoder().encode(PushRegistration.signed(token: f.token, environment: .production,
                                                                    timestamp: f.seconds, by: f.phone))
        let first = await f.service.register(body, address: "2001:db8:5:6::1", now: f.now)
        let samePrefix = await f.service.register(body, address: "2001:db8:5:6:a:b:c:d", now: f.now)
        let otherPrefix = await f.service.register(body, address: "2001:db8:5:7::1", now: f.now)
        XCTAssertEqual([first.status, samePrefix.status, otherPrefix.status], [200, 429, 200])
    }

    func testACallRingsEachDeviceOnceHoweverOftenItIsSent() async throws {
        let f = Fixture()
        let callID = UUID()
        let body = try f.ring(callID: callID)
        let first = await f.service.ring(body, address: f.address, now: f.now)
        let replayed = await f.service.ring(body, address: f.address, now: f.now.addingTimeInterval(5))
        let retried = await f.service.ring(try f.ring(callID: callID), address: f.address, now: f.now)
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual(try f.result(replayed).outcome, .duplicate)
        XCTAssertEqual(try f.result(retried).outcome, .duplicate)

        let iPad = P256.Signing.PrivateKey()
        let otherDevice = await f.service.ring(
            try f.ring(f.grant(sealed: f.sealed(token: Data([9, 9]), for: iPad), by: iPad), callID: callID), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(otherDevice).outcome, .sent, "The same call rings each of the person's devices")
        let count = await f.sender.pushes.count
        XCTAssertEqual(count, 2)
    }

    func testRingsAreLimitedPerHubAndDevice() async throws {
        let f = Fixture()
        for _ in 0..<2 {
            let response = await f.service.ring(try f.ring(), address: f.address, now: f.now)
            XCTAssertEqual(response.status, 200)
        }
        let third = await f.service.ring(try f.ring(), address: f.address, now: f.now)
        XCTAssertEqual(third.status, 429)
        XCTAssertEqual(try f.result(third).reason, "hubDeviceLimit")

        // Other phones of the same Hub share its ten rings a minute; the refused ring did not count.
        for index in 0..<8 {
            let phone = P256.Signing.PrivateKey()
            let grant = try f.grant(sealed: f.sealed(token: Data([UInt8(index)]), for: phone), by: phone)
            let response = await f.service.ring(try f.ring(grant), address: f.address, now: f.now)
            XCTAssertEqual(response.status, 200)
        }
        let phone = P256.Signing.PrivateKey()
        let grant = try f.grant(sealed: f.sealed(token: Data([42]), for: phone), by: phone)
        let overHub = await f.service.ring(try f.ring(grant), address: f.address, now: f.now)
        XCTAssertEqual(overHub.status, 429)
        XCTAssertEqual(try f.result(overHub).reason, "hubLimit")
        let later = await f.service.ring(try f.ring(grant), address: f.address, now: f.now.addingTimeInterval(7))
        XCTAssertEqual(later.status, 200, "The Hub's bucket refills a ring every 6 s")
    }

    func testOneHubCannotUseUpAPhonesRingsForTheOthers() async throws {
        let f = Fixture()
        let otherHub = P256.Signing.PrivateKey()
        let thirdHub = P256.Signing.PrivateKey()
        for _ in 0..<2 {
            let response = await f.service.ring(try f.ring(), address: f.address, now: f.now)
            XCTAssertEqual(response.status, 200)
        }
        let buggyHub = await f.service.ring(try f.ring(), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(buggyHub).reason, "hubDeviceLimit")
        let other = await f.service.ring(try f.ring(f.grant(hub: otherHub), signer: otherHub), address: f.address, now: f.now)
        XCTAssertEqual(other.status, 200, "Another Hub can still ring the phone")
        let third = await f.service.ring(try f.ring(f.grant(hub: thirdHub), signer: thirdHub), address: f.address, now: f.now)
        XCTAssertEqual(third.status, 429)
        XCTAssertEqual(try f.result(third).reason, "deviceLimit", "The phone's own three a minute still hold")
    }

    func testTheDeviceLimitFollowsTheTokenHoweverManyKeysRegisteredIt() async throws {
        var limits = PushLimits()
        limits.ringsPerHubPerDevicePerMinute = 100
        let f = Fixture(limits: limits)
        // A leaked token, registered under one fresh key per ring.
        for _ in 0..<3 {
            let key = P256.Signing.PrivateKey()
            let response = await f.service.ring(try f.ring(f.grant(sealed: f.sealed(for: key), by: key)), address: f.address,
                                                now: f.now)
            XCTAssertEqual(response.status, 200)
        }
        let key = P256.Signing.PrivateKey()
        let fourth = await f.service.ring(try f.ring(f.grant(sealed: f.sealed(for: key), by: key)), address: f.address,
                                          now: f.now)
        XCTAssertEqual(fourth.status, 429)
        XCTAssertEqual(try f.result(fourth).reason, "deviceLimit")

        let sandbox = await f.service.ring(try f.ring(f.grant(sealed: f.sealed(environment: .sandbox, for: key), by: key)),
                                           address: f.address, now: f.now)
        XCTAssertEqual(sandbox.status, 200, "The same bytes on the other APNs host are another device")
    }

    func testACallRingsATokenOnceHoweverManyKeysRegisteredIt() async throws {
        let f = Fixture()
        let callID = UUID()
        let first = await f.service.ring(try f.ring(callID: callID), address: f.address, now: f.now)
        let key = P256.Signing.PrivateKey()
        let again = await f.service.ring(try f.ring(f.grant(sealed: f.sealed(for: key), by: key), callID: callID),
                                         address: f.address, now: f.now)
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual(try f.result(again).outcome, .duplicate)
    }

    func testAGoneTokenTellsTheHubToDropTheGrant() async throws {
        var limits = PushLimits()
        limits.ringsPerDevicePerMinute = 100
        limits.ringsPerHubPerDevicePerMinute = 100
        let f = Fixture(limits: limits)
        for (status, reason) in [(410, "Unregistered"), (410, "ExpiredToken"), (400, "BadDeviceToken"), (400, "DeviceTokenNotForTopic")] {
            await f.sender.answer(.refused(status: status, reason: reason))
            let response = await f.service.ring(try f.ring(), address: f.address, now: f.now)
            XCTAssertEqual(response.status, 410, reason)
            XCTAssertEqual(try f.result(response), PushRingResult(outcome: .unregistered, apnsStatus: status, reason: reason))
        }
    }

    func testAFailedSendCanBeRetriedWithoutCountingAsARing() async throws {
        let f = Fixture()
        let callID = UUID()
        await f.sender.answer(.unreachable)
        let unreachable = await f.service.ring(try f.ring(callID: callID), address: f.address, now: f.now)
        XCTAssertEqual(unreachable.status, 503)
        await f.sender.answer(.refused(status: 503, reason: "ServiceUnavailable"))
        let unavailable = await f.service.ring(try f.ring(callID: callID), address: f.address, now: f.now)
        XCTAssertEqual(unavailable.status, 503)
        XCTAssertEqual(try f.result(unavailable), PushRingResult(outcome: .failed, apnsStatus: 503, reason: "ServiceUnavailable"))
        await f.sender.answer(.refused(status: 403, reason: "InvalidProviderToken"))
        let misconfigured = await f.service.ring(try f.ring(callID: callID), address: f.address, now: f.now)
        XCTAssertEqual(misconfigured.status, 502)

        await f.sender.answer(.sent)
        let retried = await f.service.ring(try f.ring(callID: callID), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(retried).outcome, .sent, "Nothing rang before, so the retry rings")
    }

    func testLogsNeverCarryTokensGrantsOrPayloads() async throws {
        let f = Fixture()
        let grant = try f.grant()
        let registration = try PushRegistration.signed(token: f.token, environment: .production, timestamp: f.seconds, by: f.phone)
        let registered = await f.service.register(try JSONEncoder().encode(registration), address: "192.0.2.7", now: f.now)
        let ring = try JSONDecoder().decode(PushRingRequest.self, from: f.ring(grant))
        _ = await f.service.ring(try JSONEncoder().encode(ring), address: f.address, now: f.now)
        await f.sender.answer(.refused(status: 410, reason: "Unregistered"))
        _ = await f.service.ring(try f.ring(grant), address: f.address, now: f.now)
        _ = await f.service.ring(try f.ring(grant, skew: 500), address: f.address, now: f.now)

        let logs = f.logs.lines.joined(separator: "\n")
        XCTAssertFalse(f.logs.lines.isEmpty)
        let secrets: [Data] = [f.token, grant.sealed, grant.signature, grant.deviceKey, grant.hubKey, ring.signature, ring.blob,
                               registration.signature, try JSONDecoder().decode(PushRegistered.self, from: registered.body).sealed]
        for secret in secrets {
            XCTAssertFalse(logs.contains(secret.base64EncodedString()), "A secret reached the logs")
            XCTAssertFalse(logs.contains(secret.map { String(format: "%02x", $0) }.joined()), "A secret reached the logs")
        }
        XCTAssertFalse(logs.contains("encrypted caller"))
        XCTAssertFalse(logs.contains("192.0.2.7"))
        XCTAssertFalse(logs.contains(f.address))
        XCTAssertTrue(logs.contains("hub=\(PushService.shortHash(grant.hubKey))"), logs)
    }

    // MARK: Alerts

    func testAnAlertReachesThePhoneWithWhatOnlyItCanRead() async throws {
        let f = Fixture(), id = UUID()
        let registration = try PushRegistration.signed(token: f.token, environment: .production, timestamp: f.seconds, alerts: true, by: f.phone)
        let registered = await f.service.register(try JSONEncoder().encode(registration), address: f.address, now: f.now)
        let sealed = try JSONDecoder().decode(PushRegistered.self, from: registered.body).sealed
        let grant = try CallGrant.signed(sealed: sealed, hubKey: f.hub.publicKey.x963Representation, expiresAt: f.seconds + 600,
                                         alerts: true, by: f.phone)
        let sent = await f.service.alert(try f.alert(grant, id: id), address: f.address, now: f.now)
        XCTAssertEqual(sent.status, 200)
        XCTAssertEqual(try f.result(sent).outcome, .sent)
        let pushes = await f.sender.alerts
        XCTAssertEqual(pushes, [AlertPush(token: f.token, environment: .production, collapse: Data(repeating: 7, count: 32),
                                          payload: PushAlertPayload(id: id, expiresAt: f.seconds + 86_400,
                                                                    hub: PushCallPayload.hubHash(for: f.hub.publicKey.x963Representation),
                                                                    blob: Data("encrypted chat".utf8)))])
        let again = await f.service.alert(try f.alert(grant, id: id), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(again).outcome, .duplicate)
        let count = await f.sender.alerts.count
        XCTAssertEqual(count, 1)
        for secret in [f.token.base64EncodedString(), sealed.base64EncodedString(), "encrypted chat"] {
            XCTAssertFalse(f.logs.lines.contains { $0.contains(secret) })
        }
    }

    /// A grant for one kind of push never serves another, whoever changes its fields.
    func testAlertsCallsAndWidgetsStayApart() async throws {
        let f = Fixture()
        let asCall = await f.service.ring(try f.ring(f.alertGrant()), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(asCall).reason, "badGrant")
        let asAlert = await f.service.alert(try f.alert(f.grant()), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(asAlert).reason, "badGrant")
        var relabelled = try f.grant()
        relabelled.alerts = true
        let forged = await f.service.alert(try f.alert(relabelled), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(forged).reason, "badGrant")
        // Signed for alerts by the phone, but for a token it registered for calls.
        let callToken = try CallGrant.signed(sealed: f.sealed(), hubKey: f.hub.publicKey.x963Representation,
                                             expiresAt: f.seconds + 600, alerts: true, by: f.phone)
        let mixed = await f.service.alert(try f.alert(callToken), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(mixed).reason, "badGrant")
        var both = try PushRegistration.signed(token: f.token, environment: .production, timestamp: f.seconds, alerts: true, by: f.phone)
        both.widgets = true
        let refused = await f.service.register(try JSONEncoder().encode(both), address: f.address, now: f.now)
        XCTAssertEqual(refused.status, 400)
        let alerts = await f.sender.alerts, rings = await f.sender.pushes
        XCTAssertTrue(alerts.isEmpty && rings.isEmpty)
    }

    func testAlertsAreRefusedAsRingsAre() async throws {
        let f = Fixture(), stranger = P256.Signing.PrivateKey()
        let cases: [(Data, String)] = [
            (Data("{}".utf8), "malformed"),
            (try f.alert(secondsLeft: 86_401), "malformed"),
            (try f.alert(secondsLeft: 0), "malformed"),
            (try f.alert(collapse: Data(repeating: 7, count: 31)), "malformed"),
            (try f.alert(f.alertGrant(expiresIn: 0)), "grantExpired"),
            (try f.alert(f.alertGrant(expiresIn: 16 * 86_400)), "grantTooLong"),
            (try f.alert(signer: stranger), "badSignature"),
            (try f.alert(at: -61), "staleRequest"),
        ]
        for (body, reason) in cases {
            let answer = await f.service.alert(body, address: f.address, now: f.now)
            XCTAssertEqual(try f.result(answer).reason, reason)
        }
        var moved = try JSONDecoder().decode(PushAlertRequest.self, from: f.alert())
        moved.collapse = Data(repeating: 8, count: 32)
        let changed = await f.service.alert(try JSONEncoder().encode(moved), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(changed).reason, "badSignature")
        let sent = await f.sender.alerts
        XCTAssertTrue(sent.isEmpty)
    }

    /// However a Hub spreads them, never more than 30 alerts in an hour reach one phone, and its calls still ring.
    func testAlertsHaveLimitsOfTheirOwn() async throws {
        let f = Fixture(), grant = try f.alertGrant()
        var sent: [Int64] = []
        for minute in Int64(0)..<180 {
            for _ in 0..<3 {
                let now = f.now.addingTimeInterval(TimeInterval(minute * 60))
                let answer = await f.service.alert(try f.alert(grant, at: minute * 60), address: f.address, now: now)
                let result = try f.result(answer)
                if result.outcome == .sent { sent.append(minute) } else { XCTAssertEqual(result.reason, "hubDeviceLimit") }
            }
        }
        for start in Int64(0)..<120 {
            XCTAssertLessThanOrEqual(sent.filter { (start..<start + 60).contains($0) }.count, 30)
        }
        XCTAssertGreaterThanOrEqual(sent.count, 60, "And they go on through the day")
        let ring = await f.service.ring(try f.ring(), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(ring).outcome, .sent)
        // Another Hub's alerts still come through.
        let other = P256.Signing.PrivateKey(), late = f.now.addingTimeInterval(180 * 60)
        let others = await f.service.alert(try f.alert(f.alertGrant(hub: other), at: 180 * 60, signer: other), address: "192.0.2.7", now: late)
        XCTAssertEqual(try f.result(others).outcome, .sent)
    }

    func testAnAlertAppleDidNotTakeDoesNotCount() async throws {
        let f = Fixture(), id = UUID()
        await f.sender.answer(.unreachable)
        for _ in 0..<12 {
            let failed = await f.service.alert(try f.alert(id: id), address: f.address, now: f.now)
            XCTAssertEqual(try f.result(failed).reason, "apnsUnreachable")
        }
        await f.sender.answer(.refused(status: 410, reason: "Unregistered"))
        let gone = await f.service.alert(try f.alert(id: UUID()), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(gone).outcome, .unregistered)
        await f.sender.answer(.sent)
        let sent = await f.service.alert(try f.alert(id: id), address: f.address, now: f.now)
        XCTAssertEqual(try f.result(sent).outcome, .sent)
    }

    // MARK: Leaving a Hub

    /// A phone that left ends every kind of grant at once, for that Hub alone.
    func testLeavingAHubEndsItsGrantsAtOnce() async throws {
        let f = Fixture(), other = P256.Signing.PrivateKey()
        let before = try f.result(await f.service.ring(try f.ring(), address: f.address, now: f.now))
        XCTAssertEqual(before.outcome, .sent, "Nothing changes for a phone that sends no note")
        let accepted = await f.service.revoke(try f.leave(), address: f.address, now: f.now)
        XCTAssertEqual(accepted.status, 200)
        let ring = try f.result(await f.service.ring(try f.ring(), address: f.address, now: f.now))
        XCTAssertEqual([ring.outcome.rawValue, ring.reason], ["grantExpired", "revoked"], "A Hub forgets a grant that expired")
        let alert = try f.result(await f.service.alert(try f.alert(), address: f.address, now: f.now))
        XCTAssertEqual(alert.reason, "revoked")
        let elsewhere = try f.result(await f.service.alert(try f.alert(f.alertGrant(hub: other), signer: other), address: f.address, now: f.now))
        XCTAssertEqual(elsewhere.outcome, .sent, "Another Hub's grant still counts")
        // Sent again days later, as it was signed, after Push restarted.
        let again = Fixture(like: f), later = f.now.addingTimeInterval(5 * 86_400)
        let repeated = await again.service.revoke(try f.leave(), address: f.address, now: later)
        XCTAssertEqual(repeated.status, 200)
        let still = try f.result(await again.service.alert(try f.alert(at: 5 * 86_400), address: f.address, now: later))
        XCTAssertEqual(still.reason, "revoked")
    }

    /// Back at the Hub under the same key, its new grant counts, even one that ends when the last did.
    func testAPhoneThatComesBackLiftsItsNote() async throws {
        let f = Fixture()
        _ = await f.service.revoke(try f.leave(), address: f.address, now: f.now)
        let now = f.now.addingTimeInterval(30)
        let back = await f.service.revoke(try f.leave(until: 0, at: 30), address: f.address, now: now)
        XCTAssertEqual(back.status, 200)
        let alert = try f.result(await f.service.alert(try f.alert(at: 30), address: f.address, now: now))
        XCTAssertEqual(alert.outcome, .sent)
        let old = await f.service.revoke(try f.leave(), address: f.address, now: now)
        XCTAssertEqual(old.status, 409, "The note it lifted does not return")
        let after = try f.result(await f.service.ring(try f.ring(skew: 30), address: f.address, now: now))
        XCTAssertEqual(after.outcome, .sent)
        let staleLift = await f.service.revoke(try f.leave(until: 0, at: 0), address: f.address, now: f.now.addingTimeInterval(61))
        XCTAssertEqual(staleLift.status, 400)
        let leftAgain = await f.service.revoke(try f.leave(at: 40), address: f.address, now: f.now.addingTimeInterval(40))
        XCTAssertEqual(leftAgain.status, 200)
        let gone = try f.result(await f.service.alert(try f.alert(at: 40), address: f.address, now: f.now.addingTimeInterval(40)))
        XCTAssertEqual(gone.reason, "revoked")
    }

    func testOnlyThePhoneEndsItsGrants() async throws {
        let f = Fixture(), stranger = P256.Signing.PrivateKey()
        var forged = try JSONDecoder().decode(PushRevocation.self, from: f.leave(by: stranger))
        let notRegistered = await f.service.revoke(try f.leave(by: stranger), address: f.address, now: f.now)
        XCTAssertEqual(notRegistered.status, 401, "The sealed token is another phone's")
        forged.deviceKey = f.phone.publicKey.x963Representation
        let refused = await f.service.revoke(try JSONEncoder().encode(forged), address: f.address, now: f.now)
        XCTAssertEqual(refused.status, 401)
        for (end, signed) in [(Int64(-1), Int64(0)), (16 * 86_400, 0), (600, 61), (.max - f.seconds, 0)] {
            let answer = await f.service.revoke(try f.leave(until: f.seconds + end, at: signed), address: f.address, now: f.now)
            XCTAssertEqual(answer.status, 400)
        }
        let sent = try f.result(await f.service.alert(try f.alert(), address: f.address, now: f.now))
        XCTAssertEqual(sent.outcome, .sent)
    }

    /// Neither one phone nor one address fills the memory; when it is full all the same, the oldest note makes room.
    func testNotesHaveAShareEachAndACapForAll() async throws {
        var limits = PushLimits()
        (limits.registrationsPerAddressPerMinute, limits.trackedKeys) = (1_000, 5)
        (limits.revocationsPerDevice, limits.revocationsPerAddress) = (2, 3)
        let f = Fixture(limits: limits)
        func leave(token: UInt8, from address: String, at offset: Int64 = 0) async throws -> Int {
            let note = try f.leave(P256.Signing.PrivateKey(), token: Data(repeating: token, count: 32), at: offset)
            return await f.service.revoke(note, address: address, now: f.now.addingTimeInterval(TimeInterval(offset))).status
        }
        var phone: [Int] = [], address: [Int] = []
        for _ in 0..<3 { phone.append(try await leave(token: 1, from: "192.0.2.1")) }
        XCTAssertEqual(phone, [200, 200, 429])
        for token in UInt8(2)...3 { address.append(try await leave(token: token, from: "192.0.2.1")) }
        XCTAssertEqual(address, [200, 429])
        let same = await f.service.revoke(try f.leave(at: 1), address: "192.0.2.2", now: f.now.addingTimeInterval(1))
        XCTAssertEqual(same.status, 200)
        // Full now with one more; the next drops the oldest, not the latest.
        let more = [try await leave(token: 4, from: "192.0.2.3", at: 2), try await leave(token: 5, from: "192.0.2.4", at: 3)]
        XCTAssertEqual(more, [200, 200])
        let held = try f.result(await f.service.alert(try f.alert(at: 3), address: f.address, now: f.now.addingTimeInterval(3)))
        XCTAssertEqual(held.reason, "revoked")
        // Every note ends with the last grant it could mean, and its share is free again.
        let later = try await leave(token: 1, from: "192.0.2.1", at: 15 * 86_400 + 4)
        XCTAssertEqual(later, 200)
    }
}
