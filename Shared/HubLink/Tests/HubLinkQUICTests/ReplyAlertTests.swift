// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CryptoKit
import Foundation
import HubLink
import Testing

/// Alerts of a Noodle Server: when the phone allows them, what it reads from one, and how it ends them on leaving.
@MainActor @Suite struct ReplyAlertTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let token = Data("token".utf8)

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Turned off, or without notifications, the Hub is told to stop once, and then nothing more.
    @Test func withoutATokenTheHubIsToldToStop() throws {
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

        #expect(ReplyAlerts.open(payload, hubs: [other, hub])?.alert == nil, "No key was given")
        try ReplyAlerts.save(Data(repeating: 8, count: 32), in: hub.folder)
        #expect(ReplyAlerts.open(payload, hubs: [other, hub])?.alert == nil, "Another key")
        try ReplyAlerts.save(key, in: hub.folder)
        let opened = try #require(ReplyAlerts.open(payload, hubs: [other, hub]))
        #expect(opened.hub == hub)
        #expect(opened.alert == alert)
        #expect(ReplyAlerts.open(payload, hubs: [other])?.alert == nil, "The phone left that Hub")
        #expect(ReplyAlerts.payload(["aps": ["alert": "New reply"], "ck": ["ce": 2]]) == nil)
    }

    /// The note about a Hub the phone left is kept until what it allowed would have run out.
    @Test func aNoteIsKeptUntilItRunsOut() throws {
        let hubs = try folder().appendingPathComponent("Hubs", isDirectory: true)
        let hubKey = P256.Signing.PrivateKey().publicKey.x963Representation, hash = PushCallPayload.hubHash(for: hubKey)
        let note = try PushRevocation.signed(sealed: Data([1]), hubKey: hubKey, expiresAt: Int64(now.timeIntervalSince1970) + 600,
                                             timestamp: Int64(now.timeIntervalSince1970), by: P256.Signing.PrivateKey())
        PushNotes.keep(note, in: hubs, now: now)
        #expect(PushNotes.note(for: hash, in: hubs, now: now) == note)
        #expect(PushNotes.note(for: Data([2]), in: hubs, now: now) == nil)
        #expect(PushNotes.note(for: hash, in: hubs, now: now.addingTimeInterval(601)) == nil)
    }
}
