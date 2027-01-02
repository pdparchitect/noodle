// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import Observation
import SwiftUI
import WidgetKit

/// Foreground intents may arrive before the app has a window or has loaded its Hubs.
/// Keep the same destination as a widget tap, including whether to call.
@MainActor @Observable final class AgentOpening {
    static let shared = AgentOpening()
    var link: WidgetLink?

    func open(_ bot: WidgetBot, action: AgentAction) {
        link = action == .call ? WidgetLink(calling: bot) : WidgetLink(bot)
    }

    func pending(ready: Bool) -> WidgetLink? { ready ? link : nil }
}

enum AgentAction: String, AppEnum {
    case call, chat

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Action"
    static let caseDisplayRepresentations: [AgentAction: DisplayRepresentation] = [
        .call: DisplayRepresentation(title: "Call", image: .init(systemName: "phone.fill")),
        .chat: DisplayRepresentation(title: "Open Chat", image: .init(systemName: "bubble.left.fill")),
    ]
}

/// What the person picks when adding the control: the bot, and whether to call it or open its chat.
struct AgentControlIntent: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Agent"
    static let description = IntentDescription("Choose the agent, and whether to call it or open your chat with it.")

    @Parameter(title: "Agent")
    var bot: BotEntity?

    @Parameter(title: "Action", default: .call)
    var action: AgentAction

    init() {}
}

/// What the control does when pressed, as it was set up. Shortcuts offer Call Agent and Open Chat instead.
struct AgentControlAction: AppIntent {
    static let title: LocalizedStringResource = "Call or Open Chat with Agent"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Agent")
    var bot: BotEntity?

    @Parameter(title: "Action", default: .call)
    var action: AgentAction

    init() {}

    init(bot: BotEntity?, action: AgentAction) {
        self.bot = bot
        self.action = action
    }

    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let bot else { throw $bot.needsValueError() }
        AgentOpening.shared.open(try Shelf.bot(bot), action: action)
        return .result()
    }
}

/// A Control Center and Action Button control for one bot. One that takes no calls has its chat opened, and shows so.
struct AgentControl: ControlWidget {
    struct Shown {
        var name: String?
        var action: AgentAction
        var bot: BotEntity?
        /// Whether pressing it calls: Call chosen, and the bot takes calls.
        var calls: Bool
    }

    struct Provider: AppIntentControlValueProvider {
        func previewValue(configuration: AgentControlIntent) -> Shown {
            Shown(name: configuration.bot?.name, action: configuration.action, bot: configuration.bot,
                  calls: configuration.action == .call)
        }

        func currentValue(configuration: AgentControlIntent) async throws -> Shown {
            let shelved = configuration.bot.flatMap { Shelf.load().bot($0.id) }
            return Shown(name: shelved?.name ?? configuration.bot?.name, action: configuration.action, bot: configuration.bot,
                         calls: configuration.action == .call && shelved?.callable != false)
        }
    }

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "Agent", provider: Provider()) { value in
            ControlWidgetButton(action: AgentControlAction(bot: value.bot, action: value.action)) {
                Label(value.name ?? "Agent", systemImage: value.calls ? "phone.fill" : "bubble.left.fill")
            }
        }
        .displayName("Agent")
        .description("Call an agent or open your chat with it.")
        .promptsForUserConfiguration()
    }
}
