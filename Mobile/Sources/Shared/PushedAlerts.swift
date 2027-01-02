// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

/// A Hub the phone joined, as a push is checked against it before the app has anything else open.
struct PushedHub: Equatable {
    let folder: URL
    let name: String
    let key: LinkPublicKey

    /// The Hubs kept in `hubs`, read straight from their folders. One the phone is leaving is not among them.
    @MainActor static func all(in hubs: URL?) -> [PushedHub] {
        guard let hubs else { return [] }
        let folders = (try? FileManager.default.contentsOfDirectory(at: hubs, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard !HubPairing.isLeaving(folder),
                  let hub = try? JSONDecoder().decode(HubPairing.Hub.self, from: Data(contentsOf: folder.appendingPathComponent("hub.json")))
            else { return nil }
            return PushedHub(folder: folder, name: hub.name, key: hub.key)
        }
    }
}

/// Alerts of a Noodle Server, which reach the phone through Noodle Push as a Mac's come through iCloud. What is kept for
/// them is in the Hub's folder, where the notification extension reads it, and goes with it when the phone leaves.
enum ReplyAlerts {
    /// On for a Hub that offers them until the person turns them off for it.
    static func isOn(in folder: URL) -> Bool { !FileManager.default.fileExists(atPath: offURL(folder).path) }

    static func set(_ on: Bool, in folder: URL) {
        if on { try? FileManager.default.removeItem(at: offURL(folder)) } else { try? Data().write(to: offURL(folder)) }
    }

    /// The key this Hub seals alerts with, readable once the phone has been unlocked after starting.
    static func key(in folder: URL) -> Data? { try? Data(contentsOf: keyURL(folder)) }

    static func save(_ key: Data, in folder: URL) throws {
        try key.write(to: keyURL(folder), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func removeKey(in folder: URL) { try? FileManager.default.removeItem(at: keyURL(folder)) }

    private static func offURL(_ folder: URL) -> URL { folder.appendingPathComponent("alerts-off") }
    private static func keyURL(_ folder: URL) -> URL { folder.appendingPathComponent("alert.key") }

    /// What a push's JSON says, or nil when it is no alert.
    static func payload(_ userInfo: [AnyHashable: Any]) -> PushAlertPayload? {
        let fields = userInfo.filter { $0.key as? String != "aps" }
        guard JSONSerialization.isValidJSONObject(fields), let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
        return try? JSONDecoder().decode(PushAlertPayload.self, from: data)
    }

    /// The Hub an alert is from; nil for one the phone is not in.
    static func hub(of payload: PushAlertPayload, among hubs: [PushedHub]) -> PushedHub? {
        hubs.first { PushCallPayload.hubHash(for: $0.key.x963) == payload.hub }
    }

    /// What an alert is about; nil when the key that Hub was given does not open it.
    static func open(_ payload: PushAlertPayload, from hub: PushedHub) -> LinkAlert? {
        key(in: hub.folder).flatMap { LinkAlert.open(payload.blob, id: payload.id, with: $0) }
    }

    /// The reply to show: the one an alert names, and nothing in its place, as a later one may be none that was meant to
    /// alert. iCloud names none, so there it is the latest.
    static func reply(named id: UUID?, in messages: [LinkMessage]) -> LinkMessage? {
        messages.last { message in
            guard case .bot = message.author else { return false }
            return id == nil || message.id == id
        }
    }
}

/// The notes that end what the phone allowed a Hub it left, one for each key it had there, kept until they run out: Noodle
/// Push holds them in memory only, so they go again when that Hub still reaches the phone.
enum PushNotes {
    private struct Kept: Codable {
        var note: PushRevocation
        /// Whether Push has it, as far as the phone knows. One it has not goes again when the app starts.
        var isTaken = false
    }

    static func keep(_ note: PushRevocation, in hubs: URL, now: Date = Date()) {
        save(kept(in: hubs, now: now).filter { $0.note.hubKey != note.hubKey || $0.note.deviceKey != note.deviceKey } + [Kept(note: note)], in: hubs)
    }

    /// The notes about one Hub, or about all; `waiting` leaves out those Push has.
    static func notes(for hub: Data? = nil, waiting: Bool = false, in hubs: URL, now: Date = Date()) -> [PushRevocation] {
        kept(in: hubs, now: now).filter { kept in
            (hub == nil || PushCallPayload.hubHash(for: kept.note.hubKey) == hub) && !(waiting && kept.isTaken)
        }.map(\.note)
    }

    /// Push answers 409 to a note it has a later one for, which is as good.
    static func answered(_ status: Int, to note: PushRevocation, in hubs: URL, now: Date = Date()) {
        guard status == 200 || status == 409 else { return }
        save(kept(in: hubs, now: now).map { $0.note == note ? Kept(note: note, isTaken: true) : $0 }, in: hubs)
    }

    /// A Hub the phone left still reached it: everything about it goes again, if the phone left it at all.
    static func send(about hub: Data, in hubs: URL) async { await send(notes(for: hub, in: hubs), in: hubs) }

    /// What did not get through before, as when the phone was offline while it left.
    static func sendWaiting(in hubs: URL) async { await send(notes(waiting: true, in: hubs), in: hubs) }

    private static func send(_ notes: [PushRevocation], in hubs: URL) async {
        for note in notes {
            guard let body = try? JSONEncoder().encode(note) else { continue }
            var request = URLRequest(url: LinkCallPush.service.appendingPathComponent("v1/revoke"), timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            guard let (_, response) = try? await URLSession(configuration: .ephemeral).data(for: request) else { continue }
            answered((response as? HTTPURLResponse)?.statusCode ?? 0, to: note, in: hubs)
        }
    }

    private static func kept(in hubs: URL, now: Date) -> [Kept] {
        let kept = (try? JSONDecoder().decode([Kept].self, from: Data(contentsOf: url(hubs)))) ?? []
        return kept.filter { TimeInterval($0.note.expiresAt) > now.timeIntervalSince1970 }
    }

    private static func save(_ kept: [Kept], in hubs: URL) {
        try? JSONEncoder().encode(kept).write(to: url(hubs), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Beside the Hubs' folders, as the left one's goes.
    private static func url(_ hubs: URL) -> URL { hubs.deletingLastPathComponent().appendingPathComponent("push-notes.json") }
}
