// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore
import NoodleRuntime

/// Attach to the containing view so closing a context menu cannot dismiss the alert, and never to a
/// toolbar item: the toolbar rebuilds its items, and an alert from one shows on its own, outside the window.
/// Every button ends the request itself, and an answered request never presents again.
/// A bot waiting for sign-in gets its login's sign-in instead of the alert: see `BotSignInSheet`.
public struct AgentKickConfirmation: ViewModifier {
    let store: any BotSettingsHost
    @Binding var request: AgentKickRequest?
    @State private var answered: UUID?

    private func pending(signIn: Bool) -> AgentKickRequest? {
        request.flatMap { $0.id != answered && ($0.failure == .authenticationRequired || $0.fallbackLogin != nil) == signIn ? $0 : nil }
    }

    public func body(content: Content) -> some View {
        content.alert(request?.title ?? "Recover Bot", isPresented: Binding(
            get: { pending(signIn: false) != nil }, set: { if !$0 { answer() } }
        ), presenting: request) { request in
            Button(request.confirmTitle) {
                answer()
                store.runtime.confirmKick(request, repository: store.repository)
            }
            if request.offersNewSession {
                Button("New Session") {
                    answer()
                    store.runtime.startNewSession(agent: request.agent, repository: store.repository)
                }
            }
            Button("Cancel", role: .cancel) { answer() }
        } message: { request in
            Text(request.message)
        }
        .sheet(item: Binding(get: { pending(signIn: true) }, set: { if $0 == nil { answer() } })) { request in
            BotSignInSheet(store: store, request: request)
        }
    }

    private func answer() {
        answered = request?.id ?? answered
        request = nil
    }

    public init(store: any BotSettingsHost, request: Binding<AgentKickRequest?>) {
        self.store = store
        self._request = request
    }
}
