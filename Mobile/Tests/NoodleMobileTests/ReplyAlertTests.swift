// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CryptoKit
import Foundation
import HubLink
@testable import NoodleMobile
import Testing

/// Alerts of a Noodle Server: when the phone allows them, what it reads from one, and how it ends them on leaving.
@MainActor @Suite struct ReplyAlertTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let token = Data("token".utf8)

    private func status(offered: Bool?, expires: Date? = nil) -> LinkStatus {
        var status = LinkStatus(hubName: "Hub", userName: "Petko", planName: "", harnesses: [], endpoints: [])
        status.repliesThroughPush = offered
        status.replyPushExpiresAt = expires
        return status
    }

    private func step(token: Data?, record: CallPushRecord? = nil, status: LinkStatus?, hasKey: Bool = true) -> CallPushes.Step {
        CallPushes.step(.alerts, token: token, environment: .production, record: record, status: status, hasKey: hasKey, now: now)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A Hub that does not offer them gets nothing, and calls and alerts are allowed apart from each other.
    @Test func onlyAHubThatOffersAlertsIsAllowedThem() {
        var record = CallPushRecord(sealed: Data([1]), registeredAt: now.addingTimeInterval(-3600), token: Data(SHA256.hash(data: token)),
                                    environment: .production)
        #expect(step(token: token, status: status(offered: nil)) == .none)
        #expect(step(token: token, status: status(offered: false)) == .none)
        #expect(step(token: token, status: status(offered: true)) == .register)
        record.grantedAt = now.addingTimeInterval(-3600)
        let kept = status(offered: true, expires: now.addingTimeInterval(LinkCallPush.grantLifetime))
        #expect(step(token: token, record: record, status: kept) == .none)
        #expect(step(token: token, record: record, status: kept, hasKey: false) == .grant)
        #expect(step(token: token, record: record, status: status(offered: true, expires: now.addingTimeInterval(60))) == .grant)
        #expect(CallPushes.step(token: token, environment: .production, record: nil, status: kept, hasKey: true, now: now) == .none,
                "Alerts say nothing about calls")
    }

    /// Just started, the app does not know its token yet: no Hub is told to stop for that. Turned off, it is, either way.
    @Test func startingUpTellsNoHubToStop() {
        #expect(CallPushes.token(from: .unknown, isOn: true) == nil)
        #expect(CallPushes.token(from: .unknown, isOn: false) == .some(nil))
        #expect(CallPushes.token(from: .notAllowed, isOn: true) == .some(nil))
        #expect(CallPushes.token(from: .token(token), isOn: true) == .some(token))
        #expect(CallPushes.token(from: .token(token), isOn: false) == .some(nil))
    }

    /// Turned off, or without notifications, the Hub is told to stop once, and then nothing more.
    @Test func withoutATokenTheHubIsToldToStop() throws {
        #expect(step(token: nil, status: status(offered: true, expires: now.addingTimeInterval(60))) == .stop)
        #expect(step(token: nil, status: status(offered: true)) == .none)
        let folder = try folder()
        #expect(ReplyAlerts.isOn(in: folder))
        ReplyAlerts.set(false, in: folder)
        #expect(!ReplyAlerts.isOn(in: folder))
        ReplyAlerts.set(true, in: folder)
        #expect(ReplyAlerts.isOn(in: folder))
    }

    /// An alert opens only with the key given to the Hub it names, and iCloud's words are no alert.
    @Test func anAlertOpensWithItsHubsKeyOnly() throws {
        let hubKey = P256.Signing.PrivateKey().publicKey.x963Representation
        let hub = PushedHub(folder: try folder(), name: "Studio", key: try LinkPublicKey(x963: hubKey))
        let other = PushedHub(folder: try folder(), name: "Home", key: try LinkPublicKey(x963: P256.Signing.PrivateKey().publicKey.x963Representation))
        let key = Data(repeating: 7, count: 32), id = UUID()
        let alert = LinkAlert(kind: .reply, conversationID: UUID(), messageID: UUID(), expiresAt: 1_800_000_600)
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "Noodle", "body": "Something new from your bots"], "mutable-content": 1],
            "id": id.uuidString, "exp": 1_800_000_600, "hub": PushCallPayload.hubHash(for: hubKey).base64EncodedString(),
            "blob": try alert.sealed(id: id, with: key).base64EncodedString()]
        let payload = try #require(ReplyAlerts.payload(userInfo))

        #expect(ReplyAlerts.hub(of: payload, among: [other, hub]) == hub)
        #expect(ReplyAlerts.hub(of: payload, among: [other]) == nil, "The phone left that Hub")
        #expect(ReplyAlerts.open(payload, from: hub) == nil, "No key was given")
        try ReplyAlerts.save(Data(repeating: 8, count: 32), in: hub.folder)
        #expect(ReplyAlerts.open(payload, from: hub) == nil, "Another key")
        try ReplyAlerts.save(key, in: hub.folder)
        #expect(ReplyAlerts.open(payload, from: hub) == alert)
        #expect(ReplyAlerts.payload(["aps": ["alert": "New reply"], "ck": ["ce": 2]]) == nil)
    }

    /// Someone who hears only of mentions is shown the mention, not what was written after it; one that is not there shows
    /// nothing in its place. From iCloud, which names none, it is the latest reply.
    @Test func anAlertShowsTheReplyItNames() {
        let conversation = UUID(), bot = UUID()
        func message(_ body: String, _ author: LinkMessage.Author) -> LinkMessage {
            LinkMessage(id: UUID(), conversationID: conversation, author: author, body: body, createdAt: now, delivered: true)
        }
        let mention = message("@Ada, look", .bot(bot)), later = message("Lunch?", .bot(bot)), own = message("Coming", .you)
        let messages = [mention, later, own]
        #expect(ReplyAlerts.reply(named: mention.id, in: messages)?.body == "@Ada, look")
        #expect(ReplyAlerts.reply(named: UUID(), in: messages) == nil)
        #expect(ReplyAlerts.reply(named: own.id, in: messages) == nil)
        #expect(ReplyAlerts.reply(named: nil, in: messages)?.body == "Lunch?")
    }

    private func note(_ hubKey: Data, by key: P256.Signing.PrivateKey, lasting seconds: Int64 = 600) throws -> PushRevocation {
        try PushRevocation.signed(sealed: Data([1]), hubKey: hubKey, expiresAt: Int64(now.timeIntervalSince1970) + seconds,
                                  timestamp: Int64(now.timeIntervalSince1970), by: key)
    }

    /// Left, joined again and left again, the phone had two keys there: both are ended, each until it runs out.
    @Test func everyKeyAHubHadIsEnded() throws {
        let hubs = try folder().appendingPathComponent("Hubs", isDirectory: true)
        let hubKey = P256.Signing.PrivateKey().publicKey.x963Representation, hash = PushCallPayload.hubHash(for: hubKey)
        let other = P256.Signing.PrivateKey().publicKey.x963Representation
        let first = P256.Signing.PrivateKey(), second = P256.Signing.PrivateKey()
        let notes = [try note(hubKey, by: first), try note(hubKey, by: second, lasting: 900)], elsewhere = try note(other, by: first)
        for note in notes + [elsewhere] { PushNotes.keep(note, in: hubs, now: now) }
        #expect(PushNotes.notes(for: hash, in: hubs, now: now) == notes)
        #expect(PushNotes.notes(for: Data([2]), in: hubs, now: now).isEmpty)
        #expect(PushNotes.notes(in: hubs, now: now).count == 3)
        #expect(PushNotes.notes(for: hash, in: hubs, now: now.addingTimeInterval(601)) == [notes[1]])
        let again = try note(hubKey, by: first, lasting: 1200)
        PushNotes.keep(again, in: hubs, now: now)
        #expect(Set(PushNotes.notes(for: hash, in: hubs, now: now).map(\.expiresAt)) == [notes[1].expiresAt, again.expiresAt], "One for each key")
    }

    /// A note Push has is not sent again at the next start, but is when that Hub still reaches the phone.
    @Test func aNoteThatDidNotGetThroughWaitsForTheNextStart() throws {
        let hubs = try folder().appendingPathComponent("Hubs", isDirectory: true)
        let hubKey = P256.Signing.PrivateKey().publicKey.x963Representation, hash = PushCallPayload.hubHash(for: hubKey)
        let first = try note(hubKey, by: P256.Signing.PrivateKey()), second = try note(hubKey, by: P256.Signing.PrivateKey())
        for note in [first, second] { PushNotes.keep(note, in: hubs, now: now) }
        for failure in [0, 429, 500, 503] { PushNotes.answered(failure, to: first, in: hubs, now: now) }
        #expect(PushNotes.notes(waiting: true, in: hubs, now: now) == [first, second])
        PushNotes.answered(200, to: first, in: hubs, now: now)
        #expect(PushNotes.notes(waiting: true, in: hubs, now: now) == [second])
        PushNotes.answered(409, to: second, in: hubs, now: now)
        #expect(PushNotes.notes(waiting: true, in: hubs, now: now).isEmpty)
        #expect(PushNotes.notes(for: hash, in: hubs, now: now) == [first, second])
    }
}
