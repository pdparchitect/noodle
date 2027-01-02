// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Public Internet choices on this device, independent of the permissions a manifest declares.
@MainActor public struct NoodletInternetConsent {
    public static let restrictedLabel = "Don’t Allow"
    public static let warning = "This noodlet can send what you enter to other sites."

    public struct Scope: Codable, Hashable, Sendable {
        public let hub: Data
        public let person: UUID
        public let id: UUID

        /// Use the Hub's full public key and the destination copy, which survives updates.
        public init(hub: Data, person: UUID, id: UUID) {
            self.hub = hub
            self.person = person
            self.id = id
        }
    }

    public enum Decision: String, Codable, Sendable { case allow, offline }

    public struct Entry: Codable, Equatable, Sendable {
        public let scope: Scope
        public let title: String
        public let decision: Decision
    }

    public nonisolated static let changed = Notification.Name("NoodletInternetConsentChanged")
    private static let key = "noodletInternetConsent"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var all: [Entry] {
        guard let data = defaults.data(forKey: Self.key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    public func decision(for scope: Scope) -> Decision? {
        all.first { $0.scope == scope }?.decision
    }

    // A window and a second presentation of the same copy share one question.
    private struct Question: Hashable {
        let store: ObjectIdentifier
        let scope: Scope
    }
    private static var pending: [Question: Task<Void, Never>] = [:]

    /// Dismissing the question keeps this opening offline without making a choice for the next one.
    public func request(for scope: Scope, title: String,
                        ask: @escaping @MainActor () async -> Decision?) async -> Decision? {
        guard !Task.isCancelled else { return nil }
        if let saved = decision(for: scope) { return saved }
        let key = Question(store: ObjectIdentifier(defaults), scope: scope)
        if let other = Self.pending[key] {
            await other.value
        } else {
            let question = Task { @MainActor in
                guard !Task.isCancelled, let choice = await ask(), !Task.isCancelled else { return }
                save(choice, for: scope, title: title, prompt: true)
            }
            Self.pending[key] = question
            await withTaskCancellationHandler {
                await question.value
            } onCancel: {
                question.cancel()
            }
            if Self.pending[key] == question { Self.pending[key] = nil }
        }
        return Task.isCancelled ? nil : decision(for: scope)
    }

    public func set(_ decision: Decision, for scope: Scope, title: String) {
        save(decision, for: scope, title: title, prompt: false)
    }

    public func revoke(_ scope: Scope) {
        save(nil, for: scope, title: "", prompt: false)
    }

    public func revoke(hub: Data, person: UUID) {
        let questions = Self.pending.keys.filter { $0.store == ObjectIdentifier(defaults) }.map(\.scope)
        for scope in Set(all.map(\.scope) + questions) where scope.hub == hub && scope.person == person {
            revoke(scope)
        }
    }

    private func save(_ decision: Decision?, for scope: Scope, title: String, prompt: Bool) {
        let key = Question(store: ObjectIdentifier(defaults), scope: scope)
        let question = Self.pending.removeValue(forKey: key)
        if !prompt { question?.cancel() }
        var entries = all.filter { $0.scope != scope }
        if let decision { entries.append(Entry(scope: scope, title: title, decision: decision)) }
        defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key)
        NotificationCenter.default.post(name: Self.changed, object: scope, userInfo: ["prompt": prompt])
    }
}
