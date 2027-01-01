// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// Only a current authenticated status may enable lookup. The direct connection still
/// has to prove the Hub's identity. An answer from Push never updates the saved Hub.
@MainActor final class HubAddressLookup {
    private struct Access: Codable {
        let hub: LinkPublicKey
        let reader: LinkAddressReader
        var latest: PushAddress?
        var missed: Bool?
    }

    private let write: ((Data, URL) throws -> Void)?
    private let file: URL
    private let transport: any LinkPushTransport
    private var access: Access?
    private var pending: Task<Void, Never>?
    var missed: Bool { access?.missed == true }
    private var retry = ContinuousClock.now

    init(directory: URL, transport: any LinkPushTransport, save: ((Data, URL) throws -> Void)? = nil) {
        write = save
        file = directory.appendingPathComponent("address-reader.json")
        self.transport = transport
        access = try? JSONDecoder().decode(Access.self, from: Data(contentsOf: file))
    }

    func enabled(for hub: LinkPublicKey) -> Bool { access?.hub == hub }

    func forget() {
        pending?.cancel()
        pending = nil
        access = nil
        retry = .now
        try? FileManager.default.removeItem(at: file)
    }

    func install(_ reader: LinkAddressReader, for hub: LinkPublicKey) {
        if access?.reader == reader, access?.hub == hub {
            access?.missed = nil
            save()
            return
        }
        forget()
        access = Access(hub: hub, reader: reader)
        save()
    }

    private func save() {
        guard let access, let bytes = try? JSONEncoder().encode(access) else { return }
        if let write {
            try? write(bytes, file)
            return
        }
        #if os(Windows)
        // Standalone clients without NoodleCore. Windows Foundation traps on replaceItemAt.
        try? bytes.write(to: file, options: .atomic)
        #else
        let temporary = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        guard files.createFile(atPath: temporary.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else { return }
        defer { try? files.removeItem(at: temporary) }
        _ = rename(temporary.path, file.path)
        #endif
    }

    /// Coalesce simultaneous chat, subscription and check-in attempts. Keep a revision
    /// across launches. Recheck a cached answer against its original signed expiry.
    func hints(for hub: LinkPublicKey) async -> [LinkEndpoint] {
        guard let current = access, current.hub == hub else { return [] }
        if pending == nil, ContinuousClock.now >= retry {
            retry = .now + .seconds(3)
            pending = Task { [weak self, transport] in
                defer { if !Task.isCancelled { self?.pending = nil } }
                guard let body = try? JSONEncoder().encode(PushAddressLookup(slot: current.reader.slot)),
                      let answer = try? await transport.post(body, to: LinkCallPush.service.appendingPathComponent("v1/address/lookup"), timeout: 2),
                      !Task.isCancelled, let self, self.access?.reader == current.reader else { return }
                if answer.status == 404 {
                    // A restored Hub may have forgotten this slot. Ask it directly
                    // after the next successful check-in, even if we have a reader.
                    if !self.missed {
                        self.access?.missed = true
                        self.save()
                    }
                    return
                }
                guard answer.status == 200, answer.body.count <= 8192,
                      let record = try? JSONDecoder().decode(PushAddress.self, from: answer.body),
                      (try? current.reader.open(record, from: hub, now: Date(), after: current.latest?.issued ?? 0)) != nil else { return }
                self.access?.missed = nil
                self.access?.latest = record
                self.save()
            }
        }
        await pending?.value
        guard let access, access.reader == current.reader, !Task.isCancelled,
              let record = access.latest else { return [] }
        return (try? access.reader.open(record, from: hub, now: Date(), after: 0)) ?? []
    }
}
