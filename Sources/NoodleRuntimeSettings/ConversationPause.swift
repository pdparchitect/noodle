// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import NoodleRuntime
import SwiftUI

extension PauseTone {
    public var style: AnyShapeStyle {
        switch self {
        case .suspended: AnyShapeStyle(.secondary)
        case .passing: AnyShapeStyle(.orange)
        case .attention: AnyShapeStyle(.red)
        }
    }
}

/// Over a conversation while one of its bots waits: why, in a few words, and Sign In, Unsuspend or Kick. In a group,
/// it acts on the first bot that waits; the next shows once it is back. It sits in the toolbar, so its window presents
/// the Kick alert: see `AgentKickConfirmation`.
public struct ConversationPauseBar: View {
    let pause: ConversationPause
    let runtime: AgentRuntimeCoordinator
    let signIn: (AgentRecord) -> Void
    let unsuspend: (AgentRecord) -> Void
    let kick: (AgentRecord) -> Void

    public init(pause: ConversationPause, runtime: AgentRuntimeCoordinator, signIn: @escaping (AgentRecord) -> Void,
                unsuspend: @escaping (AgentRecord) -> Void, kick: @escaping (AgentRecord) -> Void) {
        self.pause = pause
        self.runtime = runtime
        self.signIn = signIn
        self.unsuspend = unsuspend
        self.kick = kick
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(pause.summary)
                .foregroundStyle(pause.tone.style)
                .lineLimit(1)
                .help(pause.detail ?? pause.summary)
            // In a narrow window the words give way, never the button.
            Group { button }.fixedSize()
        }
        .padding(.horizontal, 6)
    }

    @ViewBuilder private var button: some View {
        switch pause.action {
        case .signIn(let agent):
            Button("Sign In…") { signIn(agent) }
                .help("Sign in to the harness \(agent.displayName) uses")
        case .unsuspend(let agent):
            Button("Unsuspend") { unsuspend(agent) }
                .help("Let \(agent.displayName) take new turns again")
        case .kick(let agent):
            Button("Kick") { kick(agent) }
                .disabled(runtime.changingAccess.contains(agent.id))
                .help("Kick \(agent.displayName)")
        case nil:
            EmptyView()
        }
    }
}
