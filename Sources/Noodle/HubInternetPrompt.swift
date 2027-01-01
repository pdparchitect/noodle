// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodletRuntime
import SwiftUI

/// A sheet on the opening that first tried to connect, including full-screen Play.
/// Escape, closing the page and cancellation are distinct from explicit refusal.
@MainActor @Observable final class HubInternetPrompt {
    typealias Decision = NoodletInternetConsent.Decision
    private(set) var title: String?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var answer: CheckedContinuation<Decision?, Never>?
    @ObservationIgnored private var request: Task<Void, Never>?

    static func question(_ name: String, from sender: String) -> String {
        "Allow ‘\(name)’ from \(sender) to use the internet?"
    }

    func ask(_ title: String) async -> Decision? {
        guard !Task.isCancelled, answer == nil else { return nil }
        let token = generation
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.answer = continuation
                self.title = title
            }
        } onCancel: {
            Task { @MainActor in if self.generation == token { self.resolve(nil) } }
        }
    }

    func resolve(_ decision: Decision?) {
        let pending = answer
        answer = nil
        title = nil
        pending?.resume(returning: decision)
    }

    func cancel() {
        generation = UUID()
        request?.cancel()
        request = nil
        resolve(nil)
    }

    func access(_ provenance: NoodletInternetProvenance, id: UUID, name: String, sender: String?,
                consent: NoodletInternetConsent, restart: @escaping @MainActor () -> Void) -> NoodletInternetAccess? {
        cancel()
        switch provenance {
        case .unrestricted: return nil
        case .unresolved: return NoodletInternetAccess(allowed: false)
        case let .received(hub, person):
            let scope = NoodletInternetConsent.Scope(hub: hub, person: person, id: id)
            if let decision = consent.decision(for: scope) {
                return NoodletInternetAccess(allowed: decision == .allow)
            }
            let token = generation
            return NoodletInternetAccess(allowed: false) { [weak self] in
                guard let self, self.generation == token, self.request == nil else { return }
                self.request = Task { @MainActor [weak self] in
                    guard let self, self.generation == token else { return }
                    let choice = await consent.request(for: scope, title: name) {
                        guard self.generation == token else { return nil }
                        return await self.ask(Self.question(name, from: sender ?? "another person"))
                    }
                    if self.generation == token, !Task.isCancelled,
                       choice == .allow, consent.decision(for: scope) == .allow { restart() }
                }
            }
        }
    }

    static func endsOpening(_ notification: Notification, provenance: NoodletInternetProvenance, id: UUID) -> Bool {
        guard case let .received(hub, person) = provenance,
              let scope = notification.object as? NoodletInternetConsent.Scope,
              scope == .init(hub: hub, person: person, id: id) else { return false }
        return notification.userInfo?["prompt"] as? Bool != true
    }
}

struct HubInternetQuestion: View {
    let prompt: HubInternetPrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: prompt.title ?? "").font(.headline)
            Text(verbatim: NoodletInternetConsent.warning)
            HStack {
                Spacer()
                Button("Allow") { prompt.resolve(.allow) }
                Button(NoodletInternetConsent.restrictedLabel) { prompt.resolve(.offline) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 400)
        .onExitCommand { prompt.resolve(nil) }
    }
}
