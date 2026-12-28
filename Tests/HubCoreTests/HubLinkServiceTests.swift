// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubLink
import HubMac
import NoodleCore
import Observation
import XCTest

/// A device and the Hub talking over real QUIC on this Mac, as they do in the apps.
@MainActor final class HubLinkServiceTests: XCTestCase {
    private var clock = Date()

    private func fixture(router: (any RouterPortMapper)? = nil,
                         routerChecks: RouterChecks = .standard) async throws -> (Hub, HubLinkService, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil)
        // Loopback stands in for the Mac's own addresses, which a CI runner may not have.
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, port: 0, router: router,
                                  routerChecks: routerChecks,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] }, now: { [unowned self] in clock })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        return (hub, link, root.appendingPathComponent("Device"))
    }

    func testADeviceJoinsWithAnInvitationAndSeesItsPlan() async throws {
        let (hub, link, device) = try await fixture()
        let family = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: family)
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: family)

        let pairing = HubPairing(directory: device, deviceName: "Ada’s MacBook")
        await pairing.join(try link.invite(ada).url().absoluteString)

        XCTAssertNil(pairing.error)
        XCTAssertEqual(pairing.status?.hubName, "Mac mini")
        XCTAssertEqual(pairing.status?.userName, "Ada")
        XCTAssertEqual(pairing.status?.planName, "Family")
        XCTAssertEqual(pairing.status?.harnesses.map { [$0.provider, $0.providerName] }, [["codex", "Codex"]])
        XCTAssertEqual(pairing.status?.harnesses.first?.voices.isEmpty, false)
        XCTAssertEqual(hub.access.devices.map(\.name), ["Ada’s MacBook"])
        XCTAssertEqual(hub.access.devices.first?.user, ada.id)
        XCTAssertEqual(hub.access.devices.first?.key.fingerprint, pairing.keyFingerprint)
    }

    func testThePairedDeviceIsRecognisedByItsKeyAfterARelaunch() async throws {
        let (hub, link, device) = try await fixture()
        let ada = try hub.access.addUser(named: "Ada")
        await HubPairing(directory: device, deviceName: "Mac").join(try link.invite(ada).url().absoluteString)

        let family = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: family)
        hub.access.move(ada, to: family)
        let relaunched = HubPairing(directory: device, deviceName: "Mac")
        XCTAssertEqual(relaunched.hub?.name, "Mac mini")
        await relaunched.refresh()
        XCTAssertNil(relaunched.error)
        XCTAssertEqual(relaunched.status?.planName, "Family")
        XCTAssertEqual(relaunched.status?.harnesses.map(\.provider), ["claude-code"])
        XCTAssertEqual(relaunched.endpoint?.host, "::1")
        XCTAssertNotNil(hub.access.devices.first?.lastSeen)
    }

    func testARenamedHubIsKnownByItsNameOnPairedDevicesUntilItGoesBackToTheMacs() async throws {
        let (hub, link, device) = try await fixture()
        let pairing = HubPairing(directory: device, deviceName: "Mac")
        await pairing.join(try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString)

        link.customName = "  Family Hub "
        XCTAssertEqual(link.hubName, "Family Hub")
        await pairing.refresh()
        XCTAssertEqual(pairing.hub?.name, "Family Hub")
        let relaunched = HubLinkService(hubName: "Mac mini", directory: device.deletingLastPathComponent().appendingPathComponent("Hub/Link"),
                                        access: hub.access, profiles: hub.harnessProfiles)
        XCTAssertEqual(relaunched.hubName, "Family Hub")

        link.customName = ""
        await pairing.refresh()
        XCTAssertEqual(pairing.hub?.name, "Mac mini")
    }

    func testAnInvitationWorksOnce() async throws {
        let (hub, link, device) = try await fixture()
        let invitation = try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString
        await HubPairing(directory: device, deviceName: "One").join(invitation)
        let second = HubPairing(directory: device.appendingPathExtension("2"), deviceName: "Two")
        await second.join(invitation)
        XCTAssertNotNil(second.error)
        XCTAssertNil(second.hub)
        XCTAssertEqual(hub.access.devices.map(\.name), ["One"])
    }

    func testExpiredInvitationsAreRefusedByTheHub() async throws {
        let (hub, link, device) = try await fixture()
        let invitation = try link.invite(hub.access.addUser(named: "Ada"))
        // Let the Hub take in the new user first: it refreshes its gate then, which would drop the invitation once expired.
        try await Task.sleep(for: .milliseconds(200))
        clock = clock.addingTimeInterval(LinkInvitation.lifetime + 1)
        // The device's own clock may be wrong, so the Hub checks too.
        await HubPairing(directory: device, deviceName: "Mac").join(invitation.url().absoluteString, now: invitation.expires.addingTimeInterval(-1))
        XCTAssertTrue(hub.access.devices.isEmpty)
        let refused = try XCTUnwrap(hub.access.log?.entries.last)
        XCTAssertEqual(refused.what, "Tried to pair “Mac”")
        XCTAssertEqual(refused.who, "Invitation from This Mac")
        XCTAssertEqual(refused.refusal, "This invitation is no longer valid. Ask for a new one.")
    }

    func testRemovedDevicesAndUsersAreRefused() async throws {
        let (hub, link, device) = try await fixture()
        let ada = try hub.access.addUser(named: "Ada")
        let pairing = HubPairing(directory: device, deviceName: "Mac")
        await pairing.join(try link.invite(ada).url().absoluteString)
        hub.access.remove(try XCTUnwrap(hub.access.devices.first))
        await pairing.refresh()
        XCTAssertNotNil(pairing.error)

        await pairing.join(try link.invite(ada).url().absoluteString)
        XCTAssertNil(pairing.error)
        hub.access.remove(ada)
        XCTAssertTrue(hub.access.devices.isEmpty)
        await pairing.refresh()
        XCTAssertNotNil(pairing.error)
    }

    /// Only paired devices finish the handshake, so the Hub reads nothing a stranger sends.
    func testStrangersAreRefusedBeforeTheHubReadsAnything() async throws {
        let (hub, link, device) = try await fixture()
        await HubPairing(directory: device, deviceName: "Mac").join(try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString)
        do {
            _ = try await LinkClient.exchange(try LinkProtocol.encode(.status), identity: LinkIdentity(), hubKey: link.key,
                                              endpoints: link.endpoints, timeout: .seconds(5))
            XCTFail("A stranger's request reached the Hub")
        } catch {}
    }

    /// An open invitation lets in only whoever holds it: the joining device presents the invitation's own key.
    func testStrangersAreRefusedEvenWhileAnInvitationIsOpen() async throws {
        let (hub, link, _) = try await fixture()
        _ = try link.invite(hub.access.addUser(named: "Ada"))
        do {
            _ = try await LinkClient.exchange(try LinkProtocol.encode(.status), identity: LinkIdentity(), hubKey: link.key,
                                              endpoints: link.endpoints, timeout: .seconds(5))
            XCTFail("A stranger got in while an invitation was open")
        } catch {}
    }

    /// Whoever holds an invitation cannot pair a key they do not hold, such as another device's.
    func testAnInvitationCannotPairSomeoneElsesKey() async throws {
        let (hub, link, device) = try await fixture()
        let ada = try hub.access.addUser(named: "Ada"), grace = try hub.access.addUser(named: "Grace")
        await HubPairing(directory: device, deviceName: "Ada’s Mac").join(try link.invite(ada).url().absoluteString)
        let victim = try XCTUnwrap(hub.access.devices.first)

        let join = try link.invite(grace).joinIdentity()
        let forged = LinkRequest.enroll(deviceKey: victim.key, proof: try LinkIdentity().joinProof(for: join.publicKey), deviceName: "Mine")
        let (answer, _) = try await LinkClient.exchange(try LinkProtocol.encode(forged), identity: join, hubKey: link.key,
                                                        endpoints: link.endpoints, timeout: .seconds(5))
        XCTAssertEqual(try LinkProtocol.decodeResponse(answer), .failure("This device could not prove its key."))
        XCTAssertEqual(hub.access.devices, [victim])
        // The attempt used the invitation up.
        do {
            _ = try await LinkClient.exchange(try LinkProtocol.encode(.status), identity: join, hubKey: link.key,
                                              endpoints: link.endpoints, timeout: .seconds(5))
            XCTFail("A used invitation's key still got in")
        } catch {}
    }

    /// The invitation's key only joins; it reaches nothing a paired device does.
    func testAnInvitationsKeyOnlyJoins() async throws {
        let (hub, link, _) = try await fixture()
        let join = try link.invite(hub.access.addUser(named: "Ada")).joinIdentity()
        let (answer, _) = try await LinkClient.exchange(try LinkProtocol.encode(.status), identity: join, hubKey: link.key,
                                                        endpoints: link.endpoints, timeout: .seconds(5))
        XCTAssertEqual(try LinkProtocol.decodeResponse(answer), .failure("This device is not paired with Mac mini."))
        XCTAssertTrue(hub.access.devices.isEmpty)
    }

    func testRemovingADeviceEndsItsOpenStream() async throws {
        let (hub, link, device) = try await fixture()
        let pairing = HubPairing(directory: device, deviceName: "Mac")
        await pairing.join(try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString)
        let paired = try XCTUnwrap(hub.access.devices.first)
        let events = try await pairing.subscribe()
        // Past the presence window, the device counts as connected only once its stream is registered.
        clock = clock.addingTimeInterval(HubLinkService.presenceWindow + 1)
        for _ in 0..<100 where !link.isConnected(paired) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(link.isConnected(paired))

        let ended = expectation(description: "The removed device's stream ended")
        Task {
            do { for try await _ in events {} } catch {}
            ended.fulfill()
        }
        hub.access.remove(paired)
        await fulfillment(of: [ended], timeout: 5)
    }

    /// Events pushed the moment a subscription returns reach it, rather than going out before the
    /// Hub has taken the stream on.
    func testASubscriptionIsHeardFromTheMomentItReturns() async throws {
        let (hub, link, device) = try await fixture()
        let pairing = HubPairing(directory: device, deviceName: "Mac")
        await pairing.join(try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString)
        let paired = try XCTUnwrap(hub.access.devices.first)
        clock = clock.addingTimeInterval(HubLinkService.presenceWindow + 1)
        _ = try await pairing.subscribe()
        XCTAssertTrue(link.isConnected(paired))
    }

    func testInvitationsCarryTheManualAddressAndTheKey() async throws {
        let (hub, link, _) = try await fixture()
        link.manualAddress = "hub.example.com:4000"
        let invitation = try link.invite(hub.access.addUser(named: "Ada"))
        XCTAssertEqual(invitation.endpoints.last, LinkEndpoint(host: "hub.example.com", port: 4000))
        XCTAssertEqual(invitation.hubKey, try link.key)
        XCTAssertEqual(invitation.expires, clock.addingTimeInterval(LinkInvitation.lifetime))
    }

    /// Exactly what the apps do on one Mac: the invitation lists this Mac's own addresses.
    func testPairingThroughThisMacsOwnAddresses() async throws {
        guard !LinkEndpoint.local(port: 1).isEmpty else { throw XCTSkip("This Mac has no network addresses.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil)
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, port: 0)
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        let invitation = try link.invite(hub.access.addUser(named: "Ada"))
        XCTAssertFalse(invitation.endpoints.contains { ["127.0.0.1", "::1", "localhost"].contains($0.host) })

        let pairing = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await pairing.join(invitation.url().absoluteString)
        XCTAssertNil(pairing.error)
        XCTAssertEqual(pairing.status?.userName, "Ada")
        XCTAssertTrue(invitation.endpoints.contains(try XCTUnwrap(pairing.endpoint)))
    }

    /// A development Hub listens on its own port so it can run beside the released one.
    func testTheHubListensOnThePortItIsGiven() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root, messenger: nil, linkPort: 38_416)
        hub.link.manualAddress = "hub.example.com"
        XCTAssertEqual(hub.link.manualEndpoint, LinkEndpoint(host: "hub.example.com", port: 38_416))
    }

    func testDevicesThatCheckedInRecentlyCountAsConnected() async throws {
        let (hub, link, device) = try await fixture()
        let ada = try hub.access.addUser(named: "Ada")
        _ = try hub.access.addUser(named: "Grace")
        let pairing = HubPairing(directory: device, deviceName: "Mac")
        await pairing.join(try link.invite(ada).url().absoluteString)
        XCTAssertEqual(link.connectedDevices.map(\.name), ["Mac"])
        XCTAssertEqual(link.connectedUsers.map(\.name), ["Ada"])

        clock = clock.addingTimeInterval(HubLinkService.presenceWindow + 1)
        XCTAssertTrue(link.connectedDevices.isEmpty)
        await pairing.refresh()
        XCTAssertEqual(link.connectedUsers.map(\.name), ["Ada"])
    }

    func testADevicePairsAnotherForItsOwnUserUnlessTheOwnerTurnsItOff() async throws {
        let (hub, link, device) = try await fixture()
        _ = try hub.access.addUser(named: "Bea")
        let ada = try hub.access.addUser(named: "Ada")
        let phone = HubPairing(directory: device, deviceName: "Ada’s iPhone")
        await phone.join(try link.invite(ada).url().absoluteString)
        XCTAssertEqual(phone.status?.canPairDevices, true)

        let invitation = try await phone.invite()
        XCTAssertEqual(invitation.userName, "Ada")
        let tablet = HubPairing(directory: device.appendingPathExtension("2"), deviceName: "Ada’s iPad")
        await tablet.join(invitation.url().absoluteString)
        XCTAssertNil(tablet.error)
        XCTAssertEqual(hub.access.devices.map(\.name), ["Ada’s iPhone", "Ada’s iPad"])
        XCTAssertEqual(hub.access.devices.map(\.user), [ada.id, ada.id])
        XCTAssertEqual(tablet.status?.canPairDevices, true)

        hub.access.setCanPairDevices(false, for: ada)
        await phone.refresh()
        XCTAssertEqual(phone.status?.canPairDevices, false)
        do {
            _ = try await phone.invite()
            XCTFail("A user not allowed to pair devices made an invitation")
        } catch {}
    }

    func testADeviceJoinsSeveralHubsAndLeavesOne() async throws {
        let (home, homeLink, device) = try await fixture()
        let (friend, friendLink, _) = try await fixture()
        let hubs = HubMemberships(directory: device, deviceName: "Mac")
        await hubs.join(try homeLink.invite(home.access.addUser(named: "Ada")).url().absoluteString)
        await hubs.join(try friendLink.invite(friend.access.addUser(named: "Ada")).url().absoluteString)
        XCTAssertNil(hubs.joinError)
        XCTAssertEqual(hubs.hubs.map(\.hub?.key), [try homeLink.key, try friendLink.key])
        // Each Hub sees its own key for this device, so Hubs cannot tell they share it.
        XCTAssertNotEqual(home.access.devices.first?.key, friend.access.devices.first?.key)

        hubs.leave(hubs.hubs[0])
        let relaunched = HubMemberships(directory: device, deviceName: "Mac")
        XCTAssertEqual(relaunched.hubs.map(\.hub?.key), [try friendLink.key])
        await relaunched.hubs[0].refresh()
        XCTAssertNil(relaunched.hubs[0].error)
    }

    /// Leaving is immediate on the device, and the Hub hears of it and unpairs the device.
    func testLeavingTellsTheHub() async throws {
        let (hub, link, device) = try await fixture()
        let hubs = HubMemberships(directory: device, deviceName: "Mac")
        await hubs.join(try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString)
        XCTAssertEqual(hub.access.devices.count, 1)
        hubs.leave(hubs.hubs[0])
        XCTAssertTrue(hubs.hubs.isEmpty)
        await hubs.sendLeaves()
        XCTAssertTrue(hub.access.devices.isEmpty)
        XCTAssertFalse(hubs.hasUnsentLeaves)
        // Its key goes once the Hub has heard.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: device.path), [])
        let entry = try XCTUnwrap(hub.access.log?.entries.last)
        XCTAssertEqual(entry.what, "Unpaired “Mac” from Ada")
        XCTAssertEqual(entry.who, "Ada on Mac")
    }

    /// A Hub that cannot be reached is told later, even after a relaunch; the device is gone from the list at once.
    func testALeaveWaitsUntilTheHubCanBeReached() async throws {
        let (hub, link, device) = try await fixture()
        guard case .listening(let port) = link.state else { return XCTFail("not listening") }
        let hubs = HubMemberships(directory: device, deviceName: "Mac")
        await hubs.join(try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString)
        link.stop()
        hubs.leave(hubs.hubs[0])
        XCTAssertTrue(hubs.hubs.isEmpty)
        await hubs.sendLeaves()
        XCTAssertTrue(hubs.hasUnsentLeaves)
        XCTAssertEqual(hub.access.devices.count, 1)

        let relaunched = HubMemberships(directory: device, deviceName: "Mac")
        XCTAssertTrue(relaunched.hubs.isEmpty)
        XCTAssertTrue(relaunched.hasUnsentLeaves)
        // The same Hub back on its port.
        let back = HubLinkService(hubName: "Mac mini", directory: device.deletingLastPathComponent().appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, port: port,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await back.start()
        addTeardownBlock { await MainActor.run { back.stop() } }
        guard case .listening = back.state else { throw XCTSkip("Could not listen again on \(port)") }
        await relaunched.refreshAll()
        XCTAssertTrue(hub.access.devices.isEmpty)
        XCTAssertFalse(relaunched.hasUnsentLeaves)
    }

    private func answer(_ reply: LinkReply) throws -> LinkResponse {
        guard case .response(let data) = reply else { throw LinkError("A stream, not an answer") }
        return try LinkProtocol.decodeResponse(data)
    }

    /// Two devices racing with one invitation: the second finds it gone, which the log keeps.
    func testAnInvitationGoneMidRequestIsLogged() async throws {
        let (hub, link, _) = try await fixture()
        let enroll = LinkRequest.enroll(deviceKey: LinkIdentity().publicKey, proof: Data(), deviceName: "Mac")
        let reply = await link.reply(to: try LinkProtocol.encode(enroll), from: LinkIdentity().publicKey)
        XCTAssertEqual(try answer(reply), .failure("This invitation is no longer valid. Ask for a new one."))
        let entry = try XCTUnwrap(hub.access.log?.entries.last)
        XCTAssertEqual(entry.who, "An invitation no longer valid")
        XCTAssertEqual(entry.what, "Tried to pair “Mac”")
        XCTAssertEqual(entry.users, [])
        XCTAssertTrue(hub.access.devices.isEmpty)
    }

    /// A device left behind by a user no longer on the Hub, as a damaged access file could hold, is refused
    /// and named as well as the log can.
    func testADeviceWhoseUserIsGoneIsRefusedAndLogged() async throws {
        let (hub, link, _) = try await fixture()
        let identity = LinkIdentity()
        let device = hub.access.addDevice(named: "Old Mac", key: identity.publicKey, for: HubUser(name: "Ghost"), at: clock)
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Paired “Old Mac” for Ghost")
        for request: LinkRequest in [.users, .invite] {
            let reply = await link.reply(to: try LinkProtocol.encode(request), from: identity.publicKey)
            XCTAssertEqual(try answer(reply), .failure("This device is not paired with Mac mini."))
        }
        let refused = try XCTUnwrap(hub.access.log?.entries.suffix(2))
        XCTAssertEqual(refused.map(\.who), ["Someone on Old Mac", "Someone on Old Mac"])
        XCTAssertEqual(refused.map(\.what), ["Tried to list the users", "Tried to invite a device"])
        hub.access.remove(device)
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Unpaired “Old Mac” from someone no longer on the Hub")
    }

    /// Only a paired device can leave, and only as itself.
    func testOnlyAPairedDeviceLeaves() async throws {
        let (hub, link, _) = try await fixture()
        let join = try link.invite(hub.access.addUser(named: "Ada")).joinIdentity()
        let (answer, _) = try await LinkClient.exchange(try LinkProtocol.encode(.leave), identity: join, hubKey: link.key,
                                                        endpoints: link.endpoints, timeout: .seconds(5))
        XCTAssertEqual(try LinkProtocol.decodeResponse(answer), .failure("This device is not paired with Mac mini."))
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Tried to leave")
    }

    func testJoiningAHubAgainReplacesItsEntry() async throws {
        let (hub, link, device) = try await fixture()
        let ada = try hub.access.addUser(named: "Ada")
        let hubs = HubMemberships(directory: device, deviceName: "Mac")
        await hubs.join(try link.invite(ada).url().absoluteString)
        await hubs.join(try link.invite(ada).url().absoluteString)
        XCTAssertEqual(hubs.hubs.count, 1)
        XCTAssertEqual(hub.access.devices.count, 1)
    }

    func testAFailedJoinLeavesNothingBehind() async throws {
        let (hub, link, device) = try await fixture()
        let invitation = try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString
        let hubs = HubMemberships(directory: device, deviceName: "Mac")
        await hubs.join(invitation)
        hubs.leave(hubs.hubs[0])
        await hubs.join(invitation)
        XCTAssertNotNil(hubs.joinError)
        XCTAssertTrue(hubs.hubs.isEmpty)
        XCTAssertTrue(HubMemberships(directory: device, deviceName: "Mac").hubs.isEmpty)
    }

    func testSettingsRedrawWhenTheNetworkChanges() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil)
        var hosts = ["192.168.1.2"]
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles,
                                  localEndpoints: { port in hosts.map { LinkEndpoint(host: $0, port: port) } })
        XCTAssertEqual(link.endpoints.map(\.host), ["192.168.1.2"])
        let redraw = expectation(description: "redraw")
        withObservationTracking { _ = link.endpoints } onChange: { redraw.fulfill() }
        hosts.append("100.90.1.2")
        link.networkChanged()
        await fulfillment(of: [redraw], timeout: 1)
        XCTAssertEqual(link.endpoints.map(\.host), ["192.168.1.2", "100.90.1.2"])
    }

    func testSettingsRedrawWhenATailscaleNameTurnsUp() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil)
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles,
                                  localEndpoints: { [LinkEndpoint(host: "100.90.1.2", port: $0)] })
        let redraw = expectation(description: "redraw")
        withObservationTracking { _ = link.endpoints } onChange: { redraw.fulfill() }
        NotificationCenter.default.post(name: LinkEndpoint.localNamesChanged, object: nil)
        await fulfillment(of: [redraw], timeout: 1)
    }

    func testTheRoutersOutsideAddressReachesInvitationsAndPairedDevices() async throws {
        let outside = LinkEndpoint(host: "203.0.113.9", port: 38_415)
        let router = StandInRouter(.success(RouterMapping(endpoint: outside, method: .natPMP, lifetime: 3600)))
        let (hub, link, device) = try await fixture(router: router)
        XCTAssertEqual(link.router, .open(RouterMapping(endpoint: outside, method: .natPMP, lifetime: 3600)))
        let invitation = try link.invite(hub.access.addUser(named: "Ada"))
        XCTAssertTrue(invitation.endpoints.contains(outside))

        let pairing = HubPairing(directory: device, deviceName: "Phone")
        await pairing.join(invitation.url().absoluteString)
        XCTAssertEqual(pairing.hub?.endpoints.contains(outside), true)
    }

    func testTurningTheRouterPortOffClosesIt() async throws {
        let outside = LinkEndpoint(host: "203.0.113.9", port: 38_415)
        let router = StandInRouter(.success(RouterMapping(endpoint: outside, method: .upnp, lifetime: 0)))
        let (_, link, _) = try await fixture(router: router)
        let closed = expectation(description: "The router port is closed")
        await router.onUnmap { closed.fulfill() }

        link.opensRouterPort = false
        XCTAssertEqual(link.router, .off)
        XCTAssertFalse(link.endpoints.contains(outside))
        await fulfillment(of: [closed], timeout: 10)
    }

    func testTheRouterChoiceIsRemembered() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-link-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root, messenger: nil)
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, port: 0)
        XCTAssertTrue(link.opensRouterPort)
        link.opensRouterPort = false
        let relaunched = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Link"),
                                        access: hub.access, profiles: hub.harnessProfiles, port: 0)
        XCTAssertFalse(relaunched.opensRouterPort)
    }

    func testARouterThatCannotOpenThePortSaysWhy() async throws {
        let router = StandInRouter(.failure(RouterMappingError("The router has no public address.")))
        let (_, link, _) = try await fixture(router: router)
        XCTAssertEqual(link.router, .failed("The router has no public address."))
        XCTAssertEqual(link.endpoints, [LinkEndpoint(host: "::1", port: link.endpoints[0].port)])
    }

    /// Checks every few milliseconds instead of every few minutes.
    private static let quickChecks = RouterChecks(interval: .milliseconds(50), firstRetry: .milliseconds(20),
                                                  longestRetry: .milliseconds(80), settle: .milliseconds(10))

    func testTheLeaseIsRenewedLongBeforeItEnds() async throws {
        let mapping = RouterMapping(endpoint: LinkEndpoint(host: "203.0.113.9", port: 38_415), method: .natPMP, lifetime: 3600)
        let router = StandInRouter(.success(mapping))
        let (_, link, _) = try await fixture(router: router, routerChecks: Self.quickChecks)

        await waitForRouter { await router.renewals >= 3 }
        let renewals = await router.renewals, maps = await router.maps
        XCTAssertGreaterThanOrEqual(renewals, 3)
        XCTAssertEqual(maps, 1, "A port the router still forwards is renewed, not mapped again")
        XCTAssertEqual(link.router, .open(mapping))
    }

    func testAPortTheRouterForgotIsOpenedAgainAtTheNextCheck() async throws {
        let outside = LinkEndpoint(host: "203.0.113.9", port: 38_415)
        let mapping = RouterMapping(endpoint: outside, method: .upnp, lifetime: 0)
        let router = StandInRouter(.success(mapping))
        let (_, link, _) = try await fixture(router: router, routerChecks: Self.quickChecks)

        // The router restarted and lost its port table, and its control address with it.
        await router.answer(.success(mapping), renewing: .failure(RouterMappingError("The router did not answer.")))
        await waitForRouter { await router.maps >= 3 }
        let maps = await router.maps
        XCTAssertGreaterThanOrEqual(maps, 3)
        XCTAssertEqual(link.router, .open(mapping))
        XCTAssertTrue(link.endpoints.contains(outside))
    }

    func testANewOutsideAddressReachesPairedDevicesAtTheirNextCheckIn() async throws {
        let before = LinkEndpoint(host: "203.0.113.9", port: 38_415), after = LinkEndpoint(host: "198.51.100.7", port: 38_415)
        let router = StandInRouter(.success(RouterMapping(endpoint: before, method: .natPMP, lifetime: 3600)))
        let (hub, link, device) = try await fixture(router: router, routerChecks: Self.quickChecks)
        let pairing = HubPairing(directory: device, deviceName: "Phone")
        await pairing.join(try link.invite(hub.access.addUser(named: "Ada")).url().absoluteString)
        XCTAssertEqual(pairing.hub?.endpoints.contains(before), true)

        await router.answer(.success(RouterMapping(endpoint: after, method: .natPMP, lifetime: 3600)))
        await waitUntil { link.endpoints.contains(after) }
        XCTAssertTrue(link.endpoints.contains(after))
        XCTAssertFalse(link.endpoints.contains(before))

        await pairing.refresh()
        XCTAssertEqual(pairing.hub?.endpoints.contains(after), true)
        XCTAssertEqual(pairing.hub?.endpoints.contains(before), false)
    }

    func testARefusingRouterIsAskedAgainWithGrowingWaitsUntilItOpensThePort() async throws {
        let refusal = RouterMappingError("The router refused to open a port.")
        let router = StandInRouter(.failure(refusal))
        let (_, link, _) = try await fixture(router: router, routerChecks: Self.quickChecks)
        XCTAssertEqual(link.router, .failed(refusal.message))

        await waitForRouter { await router.maps >= 4 }
        XCTAssertEqual(link.router, .failed(refusal.message))

        let mapping = RouterMapping(endpoint: LinkEndpoint(host: "203.0.113.9", port: 38_415), method: .natPMP, lifetime: 3600)
        await router.answer(.success(mapping))
        await waitUntil { link.router == .open(mapping) }
        XCTAssertEqual(link.router, .open(mapping))
    }

    func testANewNetworkGetsThePortOpenedAgainRightAway() async throws {
        let mapping = RouterMapping(endpoint: LinkEndpoint(host: "203.0.113.9", port: 38_415), method: .natPMP, lifetime: 3600)
        let router = StandInRouter(.success(mapping))
        let hourly = RouterChecks(interval: .seconds(3600), firstRetry: .seconds(3600), longestRetry: .seconds(3600),
                                  settle: .milliseconds(10))
        let (_, link, _) = try await fixture(router: router, routerChecks: hourly)

        link.networkChanged(to: "satisfied en0 [192.168.1.1]")
        link.networkChanged(to: "satisfied en1 [10.0.0.1]")
        await waitForRouter { await router.maps >= 2 }
        let maps = await router.maps, renewals = await router.renewals
        XCTAssertGreaterThanOrEqual(maps, 2)
        XCTAssertEqual(renewals, 0, "A new router does not hold the old one's port to renew")
        XCTAssertEqual(link.router, .open(mapping))
    }

    /// Waits a little for the Hub's next checks of the router.
    private func waitForRouter(_ condition: () async -> Bool) async {
        for _ in 0..<100 { if await condition() { return }; try? await Task.sleep(for: .milliseconds(20)) }
    }
}

/// A router that answers from a script, so no test touches the real one.
private actor StandInRouter: RouterPortMapper {
    private var result: Result<RouterMapping, Error>
    /// What checking an open port finds, when not what mapping it afresh gives.
    private var renewal: Result<RouterMapping, Error>?
    private var unmapped: (@Sendable () -> Void)?
    private(set) var maps = 0
    private(set) var renewals = 0

    init(_ result: Result<RouterMapping, Error>) { self.result = result }

    func answer(_ result: Result<RouterMapping, Error>, renewing renewal: Result<RouterMapping, Error>? = nil) {
        self.result = result
        self.renewal = renewal
    }

    func onUnmap(_ action: @escaping @Sendable () -> Void) { unmapped = action }

    func map(port: UInt16) async throws -> RouterMapping {
        maps += 1
        return try result.get()
    }

    func renew(_ mapping: RouterMapping) async throws -> RouterMapping {
        renewals += 1
        return try (renewal ?? result).get()
    }

    func unmap(_ mapping: RouterMapping) async { unmapped?() }
}
