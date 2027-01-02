// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodletRuntime
import SwiftUI

/// One opening owns its prompt. Late callbacks from an old web view cannot present it again.
@MainActor @Observable final class PhoneInternetPrompt {
    typealias Consent = NoodletInternetConsent
    private let store: Consent
    init(defaults: UserDefaults = .standard) { store = Consent(defaults: defaults) }
    private(set) var scope: Consent.Scope?
    private(set) var question = ""
    private(set) var active = false
    private var generation = UUID()
    private var pending: CheckedContinuation<Consent.Decision?, Never>?
    private var request: Task<Void, Never>?
    var requesting: Bool { request != nil }
    var presented: Bool { pending != nil }

    func answer(_ choice: Consent.Decision?) {
        let reply = pending
        pending = nil
        reply?.resume(returning: choice)
    }

    func dismissIfUnanswered() {
        let token = generation
        Task { @MainActor in
            if generation == token { answer(nil) }
        }
    }

    func cancel() {
        generation = UUID()
        active = false
        scope = nil
        request?.cancel()
        request = nil
        answer(nil)
    }

    func access(_ provenance: NoodletInternetProvenance, id: UUID, title: String,
                sender: String?, restart: @escaping @MainActor () -> Void) -> NoodletInternetAccess? {
        cancel()
        active = true
        switch provenance {
        case .unrestricted: return nil
        case .unresolved: return NoodletInternetAccess(allowed: false)
        case let .received(hub, person):
            let scope = Consent.Scope(hub: hub, person: person, id: id)
            self.scope = scope
            let store = self.store
            if let choice = store.decision(for: scope) { return NoodletInternetAccess(allowed: choice == .allow) }
            let token = generation
            question = "Allow ‘" + title + "’ from " + (sender ?? "another person") + " to use the internet?"
            return NoodletInternetAccess(allowed: false) { [weak self] in
                guard let self, self.generation == token, self.request == nil else { return }
                self.request = Task { @MainActor in
                    guard self.generation == token else { return }
                    let choice = await store.request(for: scope, title: title) {
                        guard self.generation == token else { return nil }
                        return await withCheckedContinuation { self.pending = $0 }
                    }
                    guard self.generation == token, !Task.isCancelled else { return }
                    self.request = nil
                    if choice == .allow, store.decision(for: scope) == .allow { restart() }
                }
            }
        }
    }
}

struct PhoneInternetAccount: Equatable {
    let hub: Data?
    let person: UUID?

    @MainActor init(_ chats: HubChats) {
        self.init(hub: chats.pairing.hub?.key.x963, person: chats.pairing.status?.userID)
    }

    init(hub: Data?, person: UUID?) {
        self.hub = hub
        self.person = person
    }

    func matches(_ scope: NoodletInternetConsent.Scope) -> Bool {
        hub == scope.hub && person == scope.person
    }

    func grantPerson(listedShare: Bool, owner: UUID?) throws -> UUID? {
        guard listedShare || owner != nil else { return nil }
        guard hub != nil, let person else { throw AppletError("Reconnect to the Hub to open this shared noodlet.") }
        return person
    }
}

struct PhoneInternetRow: Identifiable {
    let entry: NoodletInternetConsent.Entry
    let sender: String?
    let hubName: String
    var id: NoodletInternetConsent.Scope { entry.scope }
    var detail: String { sender.map { "Shared by " + $0 + " · " + hubName } ?? hubName }

    func detail(in rows: [Self]) -> String {
        let matches = rows.filter { $0.entry.title == entry.title && $0.detail == detail }
        guard matches.count > 1 else { return detail }
        // Keep the same copy number when the choice changes or the listing order changes.
        let sorted = matches.sorted {
            if $0.id.hub != $1.id.hub { return $0.id.hub.lexicographicallyPrecedes($1.id.hub) }
            if $0.id.person != $1.id.person { return $0.id.person.uuidString < $1.id.person.uuidString }
            return $0.id.id.uuidString < $1.id.id.uuidString
        }
        guard let index = sorted.firstIndex(where: { $0.id == id }) else { return detail }
        return detail + " · Copy " + String(index + 1)
    }
}

struct PhoneInternetSettings: View {
    let chats: [HubChats]
    @State private var entries = NoodletInternetConsent().all

    private var copies: [PhoneInternetRow] {
        chats.flatMap { chat -> [PhoneInternetRow] in
            let account = PhoneInternetAccount(chat)
            return entries.compactMap { entry in
                guard account.matches(entry.scope), let hub = chat.pairing.hub else { return nil }
                return PhoneInternetRow(entry: entry, sender: chat.library.share(of: entry.scope.id)?.ownerName,
                                        hubName: hub.name)
            }
        }
    }

    var body: some View {
        let rows = copies
        ForEach(rows) { row in
            Picker(selection: Binding(get: { row.entry.decision }, set: { decision in
                guard row.entry.decision != decision, copies.contains(where: { $0.id == row.id }) else { return }
                NoodletInternetConsent().set(decision, for: row.id, title: row.entry.title)
            })) {
                Text("Not allowed").tag(NoodletInternetConsent.Decision.offline)
                Text("Allowed").tag(NoodletInternetConsent.Decision.allow)
            } label: {
                VStack(alignment: .leading) {
                    Text(verbatim: row.entry.title)
                    Text(verbatim: row.detail(in: rows)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NoodletInternetConsent.changed)) { _ in
            entries = NoodletInternetConsent().all
        }
    }
}
