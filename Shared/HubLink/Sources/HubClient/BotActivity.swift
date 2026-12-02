import Foundation
import HubLink

extension LinkBotPhase {
    /// The phase in a few words, as a status line shows it.
    public var name: String {
        switch self {
        case .offline: "offline"
        case .starting: "starting"
        case .ready: "ready"
        case .working: "working…"
        case .failed: "needs a kick"
        }
    }
}

extension LinkBot {
    /// What the bot is doing, as the apps show it beside its name: why it is paused, or else its phase and the line
    /// it set itself. Nil when the Hub says nothing of either.
    public var activity: String? {
        let parts = pause.map { [$0.shown()] } ?? [phase?.name, status].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension HubChats {
    /// The reactions a person picks from, in the order offered.
    public static let reactions = ["👍", "❤️", "😂", "🎉", "👀", "❓"]
}
