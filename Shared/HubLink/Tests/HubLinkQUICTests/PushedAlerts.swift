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

    /// The Hub an alert is from and what it is about; nil from one the phone is not in, or that its key does not open.
    static func open(_ payload: PushAlertPayload, hubs: [PushedHub]) -> (hub: PushedHub, alert: LinkAlert)? {
        guard let hub = hubs.first(where: { PushCallPayload.hubHash(for: $0.key.x963) == payload.hub }),
              let key = key(in: hub.folder), let alert = LinkAlert.open(payload.blob, id: payload.id, with: key) else { return nil }
        return (hub, alert)
    }
}

/// The notes that end what the phone allowed a Hub it left, kept until they run out: Noodle Push holds them in memory only,
/// so one goes again when that Hub still reaches the phone.
enum PushNotes {
    static func keep(_ note: PushRevocation, in hubs: URL, now: Date = Date()) {
        var notes = all(in: hubs, now: now)
        notes[PushCallPayload.hubHash(for: note.hubKey).base64EncodedString()] = note
        try? JSONEncoder().encode(notes).write(to: url(hubs), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func note(for hub: Data, in hubs: URL, now: Date = Date()) -> PushRevocation? { all(in: hubs, now: now)[hub.base64EncodedString()] }

    /// Sends the note about a Hub, if the phone left it.
    static func send(for hub: Data, in hubs: URL) async {
        guard let note = note(for: hub, in: hubs), let body = try? JSONEncoder().encode(note) else { return }
        var request = URLRequest(url: LinkCallPush.service.appendingPathComponent("v1/revoke"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        _ = try? await URLSession(configuration: .ephemeral).data(for: request)
    }

    private static func all(in hubs: URL, now: Date) -> [String: PushRevocation] {
        let notes = (try? JSONDecoder().decode([String: PushRevocation].self, from: Data(contentsOf: url(hubs)))) ?? [:]
        return notes.filter { TimeInterval($0.value.expiresAt) > now.timeIntervalSince1970 }
    }

    /// Beside the Hubs' folders, as the left one's goes.
    private static func url(_ hubs: URL) -> URL { hubs.deletingLastPathComponent().appendingPathComponent("push-notes.json") }
}
