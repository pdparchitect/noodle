// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

/// Asking a bot how it is getting on without typing anything. It is a message like any other, so it works with every
/// bot, Hub and harness; bots' instructions say what a poke wants.
public enum Poke {
    public static let title = "Poke"
    public static let symbol = "hand.point.right"
    public static let message = "👉 Poke! How is it going?"

    /// Whether to offer one: not where no message can be sent now, nor while the last one waits for its answer.
    public static func isOffered(lastMessage: String?, unavailable: Bool) -> Bool { !unavailable && lastMessage != message }
}
