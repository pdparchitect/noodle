// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CryptoKit
import Foundation
import HubLink
import ProductIdentity
import PushKit
import Security
import UIKit
import UserNotifications
import WidgetKit

// Calls from bots ring the phone through Noodle Push while Noodle is closed or away from its Hub: the
// phone registers its VoIP token with Push, gives each Hub a grant to ring it and a key to say who is
// calling, and reports each VoIP push to the call screen the moment it arrives, as iOS requires.

/// Which APNs host the phone's VoIP token belongs to, and whether this build can be rung at all.
enum CallPushEnvironment {
    /// The bundle ID Noodle Push's VoIP topic belongs to. A build with another, such as Noodle Dev, gets
    /// tokens for a topic Push does not send to, so it does not register.
    static let servedBundleID = "com.pdparchitect.noodle.mobile"

    static func current(bundle: Bundle = .main) -> PushAPNsEnvironment {
        environment(profile: bundle.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) })
    }

    /// A build Xcode installs carries its provisioning profile, whose `aps-environment` says `development`
    /// for Apple's sandbox. TestFlight and the App Store carry none, and push in production.
    static func environment(profile: Data?) -> PushAPNsEnvironment {
        guard let profile, let text = String(data: profile, encoding: .isoLatin1),
              let key = text.range(of: "<key>aps-environment</key>") else { return .production }
        return text[key.upperBound...].prefix(200).contains("<string>development</string>") ? .sandbox : .production
    }
}

/// The key each Hub encrypts who is calling with, by the hash of the Hub's key, which is how a push names
/// its Hub. Readable once the phone has been unlocked after starting, so a push reads it while locked.
protocol CallKeys: AnyObject {
    func key(for hub: Data) -> Data?
    func save(_ key: Data, for hub: Data) throws
    func remove(for hub: Data)
    var hubs: [Data] { get }
}

/// The call keys in the keychain, on this phone only.
final class KeychainCallKeys: CallKeys {
    private let service = "Noodle call keys"

    private func query(_ hub: Data? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        if let hub { query[kSecAttrAccount] = hub.base64EncodedString() }
        return query
    }

    func key(for hub: Data) -> Data? {
        var query = query(hub)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    func save(_ key: Data, for hub: Data) throws {
        remove(for: hub)
        var item = query(hub)
        item[kSecValueData] = key
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw LinkError("The call key could not be kept (\(status)).") }
    }

    func remove(for hub: Data) { SecItemDelete(query(hub) as CFDictionary) }

    var hubs: [Data] {
        var query = query()
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[CFString: Any]] else { return [] }
        return items.compactMap { ($0[kSecAttrAccount] as? String).flatMap { Data(base64Encoded: $0) } }
    }
}

/// What the phone lets a Hub send through Push: a call, which rings, or an alert about what waits for the person.
enum PushWay: Hashable {
    case calls, alerts

    func isOffered(by status: LinkStatus) -> Bool { self == .calls ? status.ringsThroughPush : status.repliesThroughPush == true }
    func expiry(in status: LinkStatus) -> Date? { self == .calls ? status.callPushExpiresAt : status.replyPushExpiresAt }
    func request(_ push: LinkCallPush) -> LinkRequest { self == .calls ? .callPush(push) : .replyPush(push) }
    var fileName: String { self == .calls ? "call-push.json" : "alert-push.json" }
}

/// What the phone last registered with Push for one Hub, kept in that Hub's folder: the sealed token it
/// grants that Hub, and what it was sealed from, to know when to register again.
struct CallPushRecord: Codable, Equatable {
    var sealed: Data
    var registeredAt: Date
    /// SHA-256 of the phone's token, which is all the phone needs to tell a new one.
    var token: Data
    var environment: PushAPNsEnvironment
    /// When the phone last gave the Hub a grant for it, and until when that grant lasts, so it does not send
    /// another at every check while the Hub's status is behind or the Hub keeps refusing it.
    var grantedAt: Date?
    var grantExpiresAt: Date?

    static func load(from folder: URL, for way: PushWay = .calls) -> CallPushRecord? {
        try? JSONDecoder().decode(CallPushRecord.self, from: Data(contentsOf: folder.appendingPathComponent(way.fileName)))
    }

    func save(to folder: URL, for way: PushWay = .calls) {
        try? JSONEncoder().encode(self).write(to: folder.appendingPathComponent(way.fileName), options: [.atomic])
    }

    static func remove(from folder: URL, for way: PushWay = .calls) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(way.fileName))
    }
}

/// A call a push rings: who calls, on which Hub, for how much longer.
struct PushedCall: Equatable {
    let id: UUID
    let caller: LinkCallPushCaller
    let hub: PushedHub
    let secondsLeft: TimeInterval
}

@MainActor final class CallPushes: NSObject, @preconcurrency PKPushRegistryDelegate {
    static let shared = CallPushes()

    enum Step: Equatable {
        case none
        /// Register the token with Push and send the Hub a grant for it.
        case register
        /// Send the Hub a new grant for the token registered before.
        case grant
        /// Tell the Hub to stop: the phone has no token any more.
        case stop
    }

    /// What a push asks of the call screen.
    enum Answer: Equatable {
        case ring(PushedCall)
        /// Report it, as every VoIP push must be, and end it at once: unreadable, too late, or from a Hub
        /// the phone is not in.
        case refuse(UUID)
    }

    /// A sealed token older than this is registered again at the next renewal; Push refuses them at 90 days.
    static let registrationAge: TimeInterval = 60 * 86_400
    /// How long a Hub that failed to take a grant, or Push that failed to register, is left before trying again.
    static let retryDelay: TimeInterval = 15 * 60

    /// The phone's VoIP token, once PushKit gives it; nil before, or after iOS took it back.
    var token: Data? {
        didSet { if token != oldValue { tokenChanges += 1 } }
    }
    /// The phone's ordinary push token, which alerts of a Noodle Server use. Unknown from launch until iOS gave it or the
    /// person turned out not to allow notifications, and as long as that is so no Hub hears anything: it must not be told to
    /// stop only because the app has just started, or because iOS could not be asked.
    enum AlertToken: Equatable {
        case unknown, notAllowed, token(Data)
    }

    var alertToken = AlertToken.unknown {
        didSet { if alertToken != oldValue { tokenChanges += 1 } }
    }
    private var tokenChanges = 0
    private let environment: PushAPNsEnvironment
    private let keys: any CallKeys
    private let screen: PhoneCallScreen
    private let hubs: @MainActor () -> [PushedHub]
    private let post: @Sendable (URL, Data) async throws -> (Int, Data)
    private var registry: PKPushRegistry?
    private var retryAfter: [PushWay: [URL: Date]] = [:]
    private var sessions: [UUID: PushedCallSession] = [:]

    init(environment: PushAPNsEnvironment = CallPushEnvironment.current(), keys: any CallKeys = KeychainCallKeys(),
         screen: PhoneCallScreen = .shared, hubs: @escaping @MainActor () -> [PushedHub] = { PushedHub.all(in: AppGroup.hubs) },
         post: @escaping @Sendable (URL, Data) async throws -> (Int, Data) = CallPushes.postToPush) {
        self.environment = environment
        self.keys = keys
        self.screen = screen
        self.hubs = hubs
        self.post = post
    }

    /// Listens for VoIP pushes from launch, so one that launched the app is reported at once. Only a build
    /// with the bundle ID Push sends to, on a phone with a call screen for apps.
    func start(bundleID: String? = Bundle.main.bundleIdentifier) {
        guard registry == nil, bundleID == CallPushEnvironment.servedBundleID, screen.isAvailable else { return }
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        self.registry = registry
    }

    var isListening: Bool { registry != nil }

    // MARK: Grants

    /// Keeps every joined Hub's grant current until cancelled: on each check-in, and at once when the token changes.
    func keepGrants(_ memberships: HubMemberships) async {
        if let hubs = AppGroup.hubs { Task { await PushNotes.sendWaiting(in: hubs) } }
        while !Task.isCancelled {
            await renew(memberships.hubs)
            let seen = tokenChanges
            for _ in 0..<60 where !Task.isCancelled && tokenChanges == seen { try? await Task.sleep(for: .seconds(1)) }
        }
    }

    /// What one Hub needs, from what the phone registered for it, whether it still has that Hub's call key,
    /// and what the Hub last said it keeps.
    static func step(_ way: PushWay = .calls, token: Data?, environment: PushAPNsEnvironment, record: CallPushRecord?, status: LinkStatus?,
                     hasKey: Bool, now: Date) -> Step {
        guard let status, way.isOffered(by: status) else { return .none }
        guard let token else { return way.expiry(in: status) == nil ? .none : .stop }
        guard let record, record.token == Data(SHA256.hash(data: token)), record.environment == environment,
              now.timeIntervalSince(record.registeredAt) < registrationAge else { return .register }
        // A grant went moments ago: the Hub's status may not show it yet, or the Hub refused it. Wait a while.
        if let granted = record.grantedAt, now.timeIntervalSince(granted) < grantPause { return .none }
        guard let expires = way.expiry(in: status) else {
            // The Hub keeps none, as after Push said it no longer rings the token: register afresh, though not
            // again within an hour of the last registration.
            return now.timeIntervalSince(record.registeredAt) < registrationPause ? .grant : .register
        }
        // Without its key a push from the Hub could not say who calls: give the Hub a new one.
        guard hasKey else { return .grant }
        return expires.timeIntervalSince(now) < LinkCallPush.renewal ? .grant : .none
    }

    /// How long after sending a grant the phone sends none to that Hub, whatever its status says.
    static let grantPause: TimeInterval = 15 * 60
    /// How long a registration is used again for a Hub that dropped its grant, before registering anew.
    static let registrationPause: TimeInterval = 60 * 60

    func renew(_ pairings: [HubPairing], now: Date = Date()) async {
        // Keys of Hubs whose folders are gone, as the phone left them, go too.
        let joined = Set((pairings.compactMap { $0.hub?.key } + hubs().map(\.key)).map { PushCallPayload.hubHash(for: $0.x963) })
        for hub in keys.hubs where !joined.contains(hub) { keys.remove(for: hub) }
        for pairing in pairings {
            await renew(.calls, pairing, token: token, now: now)
            if let token = Self.token(from: alertToken, isOn: ReplyAlerts.isOn(in: pairing.directory)) {
                await renew(.alerts, pairing, token: token, now: now)
            }
        }
    }

    /// The token to allow a Hub alerts with, or none to tell it to stop; nil while neither is known.
    static func token(from token: AlertToken, isOn: Bool) -> Data?? {
        guard isOn else { return .some(nil) }
        switch token {
        case .unknown: return nil
        case .notAllowed: return .some(nil)
        case .token(let token): return token
        }
    }

    /// The person turned a Hub's alerts on or off: it hears at the next check, which this brings forward.
    func setAlerts(_ on: Bool, for pairing: HubPairing) {
        ReplyAlerts.set(on, in: pairing.directory)
        retryAfter[.alerts]?[pairing.directory] = nil
        tokenChanges += 1
    }

    /// Before the phone leaves a Hub, while it still has its key for it: what the Hub was allowed ends at once, not when
    /// it runs out.
    func leaving(_ pairing: HubPairing) {
        let folder = pairing.directory, hubs = folder.deletingLastPathComponent()
        guard let hub = pairing.hub, let record = CallPushRecord.load(from: folder) ?? CallPushRecord.load(from: folder, for: .alerts),
              let note = try? pairing.pushRevocation(sealed: record.sealed) else { return }
        PushNotes.keep(note, in: hubs)
        Task { await PushNotes.send(about: PushCallPayload.hubHash(for: hub.key.x963), in: hubs) }
    }

    private func key(_ way: PushWay, hub: Data, in folder: URL) -> Data? { way == .calls ? keys.key(for: hub) : ReplyAlerts.key(in: folder) }

    private func renew(_ way: PushWay, _ pairing: HubPairing, token: Data?, now: Date) async {
        let folder = pairing.directory
        if let after = retryAfter[way]?[folder], after > now { return }
        guard let hub = pairing.hub else { return }
        let hash = PushCallPayload.hubHash(for: hub.key.x963)
        var record = CallPushRecord.load(from: folder, for: way)
        let step = Self.step(way, token: token, environment: environment, record: record, status: pairing.status,
                             hasKey: key(way, hub: hash, in: folder) != nil, now: now)
        guard step != .none else { return }
        do {
            if step == .stop {
                _ = try await pairing.request(way.request(LinkCallPush(grant: nil, callKey: nil)))
                CallPushRecord.remove(from: folder, for: way)
                if way == .alerts { ReplyAlerts.removeKey(in: folder) }
            } else {
                guard let token else { return }
                if step == .register || record == nil {
                    let registered = try await register(token, for: pairing, now: now, alerts: way == .alerts)
                    registered.save(to: folder, for: way)
                    record = registered
                }
                guard var granted = record else { return }
                let key: Data
                if let kept = self.key(way, hub: hash, in: folder) {
                    key = kept
                } else {
                    key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                    // A key the phone could not keep would leave it unable to read who calls or wrote: send nothing.
                    if way == .calls { try keys.save(key, for: hash) } else { try ReplyAlerts.save(key, in: folder) }
                }
                let expires = now.addingTimeInterval(LinkCallPush.grantLifetime)
                let grant = try pairing.callGrant(sealed: granted.sealed, expiresAt: expires, alerts: way == .alerts)
                granted.grantedAt = now
                granted.grantExpiresAt = expires
                granted.save(to: folder, for: way)
                _ = try await pairing.request(way.request(LinkCallPush(grant: grant, callKey: key)))
                Self.log.notice("A Hub may \(way == .calls ? "ring" : "alert", privacy: .public) this phone through Noodle Push for the next 14 days")
            }
            retryAfter[way]?[folder] = nil
            // The Hub's status says what it keeps now, so the next check does not send it again.
            await pairing.refresh(quietly: true)
        } catch {
            retryAfter[way, default: [:]][folder] = now.addingTimeInterval(Self.retryDelay)
            Self.log.error("Could not let a Hub \(way == .calls ? "ring" : "alert", privacy: .public) this phone through Noodle Push: \(error.localizedDescription)")
        }
    }

    /// Registers the token with Push, signed with the key this phone paired with the Hub, for a token sealed
    /// to that key alone.
    private func register(_ token: Data, for pairing: HubPairing, now: Date, widgets: Bool = false,
                          alerts: Bool = false) async throws -> CallPushRecord {
        let registration = try pairing.pushRegistration(token: token, environment: environment, widgets: widgets, alerts: alerts, now: now)
        let (status, body) = try await post(LinkCallPush.service.appendingPathComponent("v1/register"), try JSONEncoder().encode(registration))
        guard status == 200, let registered = try? JSONDecoder().decode(PushRegistered.self, from: body) else {
            throw LinkError("Noodle Push did not register this phone (HTTP \(status)).")
        }
        return CallPushRecord(sealed: registered.sealed, registeredAt: now, token: Data(SHA256.hash(data: token)), environment: environment)
    }

    nonisolated static func postToPush(_ url: URL, _ body: Data) async throws -> (Int, Data) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    // MARK: PushKit

    func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        if token != credentials.token {
            Self.log.notice("PushKit gave this phone a VoIP token for \(self.environment.rawValue, privacy: .public) pushes")
        }
        token = credentials.token
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        Self.log.notice("iOS took back this phone's VoIP token")
        token = nil
    }

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
                      completion: @escaping () -> Void) {
        guard type == .voIP else { return completion() }
        receive(payload.dictionaryPayload, completion: completion)
    }

    /// From iOS 26.4, which says when a push need not ring: the app is in front or already on a call, or the
    /// push came late. The Hub's own ring reaches an app in front, and a late call has stopped ringing.
    @available(iOS 26.4, *)
    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingVoIPPushWith payload: PKPushPayload,
                      metadata: PKVoIPPushMetadata, withCompletionHandler completion: @escaping () -> Void) {
        guard metadata.mustReport else {
            Self.log.notice("A call pushed through Noodle Push needs no call screen: Noodle is in front or on a call, or it came late")
            return completion()
        }
        receive(payload.dictionaryPayload, completion: completion)
    }

    /// What a push's JSON asks for, read without any networking, as the call screen must hear of it first.
    /// The push names its Hub by its key's hash: a Hub the phone is not in, or a caller that does not open
    /// with that Hub's key, is refused.
    static func answer(to dictionary: [AnyHashable: Any], hubs: [PushedHub], keys: any CallKeys, now: Date) -> Answer {
        guard JSONSerialization.isValidJSONObject(dictionary), let data = try? JSONSerialization.data(withJSONObject: dictionary),
              let payload = try? JSONDecoder().decode(PushCallPayload.self, from: data) else {
            log.error("Refused a call pushed through Noodle Push: its payload is unreadable")
            return .refuse(UUID())
        }
        guard let hub = hubs.first(where: { PushCallPayload.hubHash(for: $0.key.x963) == payload.hub }) else {
            log.error("Refused a call pushed through Noodle Push: it names no Hub this phone is in (\(hubs.count, privacy: .public) joined)")
            return .refuse(payload.callID)
        }
        guard let key = keys.key(for: payload.hub) else {
            log.error("Refused a call pushed through Noodle Push: this phone has no call key for its Hub")
            return .refuse(payload.callID)
        }
        guard let caller = LinkCallPushCaller.open(payload.blob, callID: payload.callID, with: key) else {
            log.error("Refused a call pushed through Noodle Push: who calls does not open with the Hub's call key")
            return .refuse(payload.callID)
        }
        // The earlier of Push's end of the ring and the Hub's own, sealed with the caller.
        let ends = min(payload.expiresAt, caller.expiresAt ?? payload.expiresAt)
        let secondsLeft = TimeInterval(ends) - now.timeIntervalSince1970
        guard secondsLeft > 0 else {
            log.error("Refused a call pushed through Noodle Push: it stopped ringing \(Int(-secondsLeft), privacy: .public) s before it arrived")
            return .refuse(payload.callID)
        }
        return .ring(PushedCall(id: payload.callID, caller: caller, hub: hub, secondsLeft: min(secondsLeft, 300)))
    }

    private func receive(_ dictionary: [AnyHashable: Any], completion: @escaping () -> Void) {
        let done = PushCompletion(completion)
        switch Self.answer(to: dictionary, hubs: hubs(), keys: keys, now: Date()) {
        case .refuse(let id):
            Self.log.notice("Ended a call pushed from a Hub this phone could not read or is not in")
            // One the phone left may still ring it, as after Push started again: its note goes once more.
            if let hubs = AppGroup.hubs, let data = try? JSONSerialization.data(withJSONObject: dictionary),
               let payload = try? JSONDecoder().decode(PushCallPayload.self, from: data) {
                Task { await PushNotes.send(about: payload.hub, in: hubs) }
            }
            screen.reportPushed(id, name: "Noodle", for: nil) { _ in done.run() }
        case .ring(let call):
            // Already ringing, as when the app heard the call from its Hub first: iOS still hears of the push.
            guard !screen.isShowing(call.id), sessions[call.id] == nil else {
                Self.log.notice("A call pushed through Noodle Push already rings here")
                return screen.reportPushed(call.id, name: call.caller.botName, for: nil) { _ in done.run() }
            }
            Self.log.notice("Ringing a call pushed through Noodle Push, \(Int(call.secondsLeft), privacy: .public) s left")
            let session = PushedCallSession(call)
            sessions[call.id] = session
            screen.reportPushed(call.id, name: call.caller.botName, for: session.line) { [weak self] rings in
                if rings {
                    done.run()
                    session.start { self?.sessions[call.id] = nil }
                } else {
                    self?.sessions[call.id] = nil
                    // iOS kept it off the call screen, as while a Focus silences Noodle: say so rather than nothing.
                    Self.notifyMissed(call) { done.run() }
                }
            }
        }
    }

    /// A call iOS would not ring shows as missed, opening its conversation, before PushKit hears it is done.
    private static func notifyMissed(_ call: PushedCall, then finish: @escaping @MainActor @Sendable () -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "Missed call from \(call.caller.botName)"
        content.body = "Your iPhone didn’t ring, as when a Focus silences Noodle."
        content.sound = .default
        content.userInfo = [LinkPush.topicField: PushTopic.topic(for: call.hub.folder),
                            LinkPush.conversationField: call.caller.conversationID.uuidString]
        let request = UNNotificationRequest(identifier: "missed-\(call.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in Task { @MainActor in finish() } }
    }

    /// What happens to calls rung through Push, without tokens, keys or who called. Read in the Mac's Console.
    nonisolated static let log = ProductLog(.mobile, .calls)
}

/// PushKit's completion handler, which may run on any thread, carried into the call screen's.
private final class PushCompletion: @unchecked Sendable {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

/// A call a push woke the app for. It rings on the call screen while the app follows the Hub that placed it,
/// to hear if it stops ringing; answering and declining go to that Hub, as for a call that rang in the app.
@MainActor final class PushedCallSession {
    let call: PushedCall
    let line = PhoneCallLine()
    private let pairing: HubPairing
    private(set) lazy var calls = PhoneCalls(open: { [pairing, call] start in
        try await Self.connect(pairing, start, call)
    }, decline: { [pairing] id in
        _ = try await pairing.request(.declineCall(id: id))
    }, system: line)
    private var following: Task<Void, Never>?

    /// How long answering waits to reach the Hub before the call fails.
    static let connectTimeout: TimeInterval = 6

    init(_ call: PushedCall) {
        self.call = call
        pairing = HubPairing(directory: call.hub.folder, deviceName: UIDevice.current.name)
    }

    /// Rings until answered and hung up, declined, stopped on the Hub or out of time; then `finished` runs.
    func start(finished: @escaping @MainActor () -> Void) {
        calls.ring(LinkIncomingCall(id: call.id, botID: call.caller.botID, conversationID: call.caller.conversationID, reason: "",
                                    secondsLeft: call.secondsLeft), name: call.caller.botName)
        following = Task { [weak self] in
            await self?.follow()
            finished()
        }
    }

    private var isOn: Bool { !calls.ringing.isEmpty || calls.call != nil }

    /// Hears from the Hub when the call stops ringing, as when another device answered it, until the call is over.
    private func follow() async {
        let listening = Task { await listen() }
        while isOn { try? await Task.sleep(for: .seconds(1)) }
        listening.cancel()
    }

    private func listen() async {
        while isOn, !Task.isCancelled {
            if let events = try? await pairing.subscribe() {
                do {
                    for try await event in events {
                        if case .callStopped(let id) = event { calls.stopRinging(id) }
                    }
                } catch {}
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Reaches the Hub to answer, giving up after a few seconds; a call that cannot reach it is left as
    /// missed on the phone, saying why.
    private static func connect(_ pairing: HubPairing, _ start: LinkCallStart, _ call: PushedCall) async throws -> any CallChannel {
        do {
            return try await withTimeout(connectTimeout) { try await pairing.channel(.startCall(start)) }
        } catch {
            let content = UNMutableNotificationContent()
            content.title = "Missed call from \(call.caller.botName)"
            content.body = "Couldn’t reach \(call.hub.name)."
            content.sound = .default
            content.userInfo = [LinkPush.topicField: PushTopic.topic(for: call.hub.folder),
                                LinkPush.conversationField: call.caller.conversationID.uuidString]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "missed-\(call.id)", content: content,
                                                                                   trigger: nil))
            CallPushes.log.error("Could not reach the Hub to answer a call: \(error.localizedDescription)")
            throw error
        }
    }

    /// The channel, or a failure once `seconds` pass first; a channel that opens later is closed.
    private static func withTimeout(_ seconds: TimeInterval,
                                    _ open: @escaping @MainActor @Sendable () async throws -> any CallChannel) async throws -> any CallChannel {
        let race = ChannelRace()
        return try await withCheckedThrowingContinuation { continuation in
            race.continuation = continuation
            let opening = Task { @MainActor in
                do { race.finish(.success(try await open())) } catch { race.finish(.failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if race.finish(.failure(LinkError("The Hub could not be reached.", isUnreachable: true))) { opening.cancel() }
            }
        }
    }
}

/// The first of opening a channel and a timeout, once; a channel that loses is closed.
@MainActor private final class ChannelRace {
    var continuation: CheckedContinuation<any CallChannel, Error>?

    @discardableResult func finish(_ result: Result<any CallChannel, Error>) -> Bool {
        guard let continuation else {
            if case .success(let channel) = result { channel.cancel() }
            return false
        }
        self.continuation = nil
        continuation.resume(with: result)
        return true
    }
}

extension CallPushes {
    /// Separate from the call registration. The app alone signs requests and keeps retry state,
    /// including when an older Push service rejects widget registrations.
    struct WidgetRegistration: Codable {
        var digest: Data?
        var retryAfter: Date
        var endpoints: [LinkEndpoint]

        func current(token: Data?, expiry: Date?, endpoints: [LinkEndpoint], now: Date) -> Bool {
            guard self.endpoints == endpoints, digest == token.map({ Data(SHA256.hash(data: $0)) }) else { return false }
            if now < retryAfter { return true }
            guard token != nil else { return expiry == nil }
            return (expiry?.timeIntervalSince(now) ?? 0) > LinkCallPush.renewal
        }
    }

    nonisolated private static func widgetToken() async -> Data? { await WidgetCenter.shared.currentPushInfo?.token }

    func keepWidgetAccess(_ memberships: HubMemberships, shelf: BotWidgetShelf) async {
        shelf.prune(keeping: Set(memberships.hubs.map(CurrentHub.name)))
        while !Task.isCancelled {
            if let widgets = try? await WidgetCenter.shared.currentConfigurations() {
                let enabled = widgets.contains { $0.kind == "Bots" || $0.kind == "Bot" }
                let token = enabled && Bundle.main.bundleIdentifier == CallPushEnvironment.servedBundleID
                    ? await Self.widgetToken() : nil
                for pairing in memberships.hubs {
                    guard !Task.isCancelled else { return }
                    await renewWidget(pairing, enabled: enabled, token: token, shelf: shelf)
                }
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func renewWidget(_ pairing: HubPairing, enabled: Bool, token: Data?, shelf: BotWidgetShelf) async {
        guard let status = pairing.status, status.supportsWidgets, let hub = pairing.hub,
              let folder = shelf.folder(CurrentHub.name(of: pairing)) else { return }
        let record = pairing.directory.appendingPathComponent("widget-access.json")
        let now = Date()
        let push = status.supportsWidgetPush ? token : nil
        let previous = try? JSONDecoder().decode(WidgetRegistration.self, from: Data(contentsOf: record))
        if !enabled {
            guard previous != nil || status.widgetPushExpiresAt != nil else { return }
            do {
                try await pairing.setWidgetAccess(enabled: false, grant: nil, directory: folder)
                try? FileManager.default.removeItem(at: record)
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("widget.key"))
            } catch { return }
            return
        }
        if previous?.current(token: push, expiry: status.widgetPushExpiresAt, endpoints: hub.endpoints, now: now) == true,
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("widget.json").path),
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("widget.key").path) { return }
        var grant: CallGrant?
        if let push, let registered = try? await register(push, for: pairing, now: now, widgets: true) {
            grant = try? pairing.callGrant(sealed: registered.sealed, expiresAt: now.addingTimeInterval(LinkCallPush.grantLifetime),
                                           widgets: true)
        }
        guard !Task.isCancelled, pairing.hub?.key == hub.key else { return }
        do {
            // Even a Hub without Push gets the separate read-only key for ordinary timeline refreshes.
            try await pairing.setWidgetAccess(enabled: true, grant: grant, directory: folder)
            let saved = WidgetRegistration(digest: push.map { Data(SHA256.hash(data: $0)) },
                                           retryAfter: now.addingTimeInterval(Self.retryDelay), endpoints: hub.endpoints)
            try JSONEncoder().encode(saved).write(to: record, options: .atomic)
            if previous == nil { WidgetCenter.shared.reloadAllTimelines() }
        } catch {
            Self.log.error("Could not update this Hub’s widget access: \(error.localizedDescription)")
        }
    }
}
