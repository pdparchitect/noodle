// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore

public struct UsageReading: Equatable, Sendable {
    public var model: String
    public var tokens: UsageTokens
    public var costUSD: Double?
    public var session: String? = nil
}

/// Turns one runtime's raw harness messages into per-call usage. Harnesses that
/// do not report usage produce nothing.
struct UsageMeter {
    /// Claude's modelUsage and cost grow for the life of the process, and a
    /// resumed session starts again from its totals before the restart.
    private var claudeTotals: [String: UsageTotal] = [:]
    private var countedCodexTokens: [String: IndexSet] = [:]

    /// `recorded` gives what the ledger already holds for a session, per model.
    mutating func readings(_ message: [String: Any], provider: HarnessProvider,
                           recorded: (String) -> [String: UsageTotal] = { _ in [:] }) -> [UsageReading] {
        switch provider {
        case .claudeCode: return claude(message, recorded: recorded)
        case .codex: return codex(message).map { [$0] } ?? []
        case .fx, .grokBuild, .openCode, .copilot, .devin, .apple: return acp(message, provider: provider).map { [$0] } ?? []
        case .muse, .antigravity: return []
        }
    }

    private mutating func claude(_ message: [String: Any], recorded: (String) -> [String: UsageTotal]) -> [UsageReading] {
        guard message["type"] as? String == "result",
              let models = message["modelUsage"] as? [String: [String: Any]] else { return [] }
        let session = message["session_id"] as? String
        // One model's names count together: on Amazon Bedrock Claude reports its own name and Bedrock's, the latter
        // at times without the canonical name, and the ledger keeps one total per model.
        var currents: [String: UsageTotal] = [:]
        for (key, usage) in models {
            let model = usage["canonicalModel"] as? String ?? Self.canonical(key)
            let sum = currents[model] ?? UsageTotal()
            currents[model] = UsageTotal(tokens: sum.tokens + UsageTokens(input: Self.int(usage["inputTokens"]),
                output: Self.int(usage["outputTokens"]), cacheRead: Self.int(usage["cacheReadInputTokens"]),
                cacheWrite: Self.int(usage["cacheCreationInputTokens"]), reasoning: Self.int(usage["thinkingTokens"])),
                costUSD: sum.costUSD + (usage["costUSD"] as? Double ?? 0))
        }
        var restored: [String: UsageTotal]?
        return currents.keys.sorted().compactMap { model in
            let current = currents[model]!
            var previous: UsageTotal
            if let counted = claudeTotals[model] {
                // A smaller total means Claude started counting again. Recorded
                // cost is a sum of differences, so it may exceed the total slightly.
                previous = Self.isBelow(current, counted) ? UsageTotal() : counted
            } else {
                if restored == nil, let session { restored = recorded(session) }
                previous = restored?[model] ?? UsageTotal()
            }
            claudeTotals[model] = current
            // A new process's totals below what was recorded cannot say what is new; they start the count, or every
            // restart would record the session's history again.
            if Self.isBelow(current, previous) { return nil }
            let (now, then) = (current.tokens, previous.tokens)
            let tokens = UsageTokens(input: now.input - then.input, output: now.output - then.output,
                cacheRead: now.cacheRead - then.cacheRead, cacheWrite: now.cacheWrite - then.cacheWrite,
                reasoning: max(0, now.reasoning - then.reasoning))
            let cost = max(0, current.costUSD - previous.costUSD)
            guard tokens.total > 0 || cost > 0 else { return nil }
            return UsageReading(model: model, tokens: tokens, costUSD: cost, session: session)
        }
    }

    private static func isBelow(_ current: UsageTotal, _ previous: UsageTotal) -> Bool {
        let (now, then) = (current.tokens, previous.tokens)
        return now.input < then.input || now.output < then.output || now.cacheRead < then.cacheRead
            || now.cacheWrite < then.cacheWrite || current.costUSD < previous.costUSD - 1e-9
    }

    /// Bedrock's name for a model, such as eu.anthropic.claude-opus-5-5, without its region and vendor.
    private static func canonical(_ key: String) -> String {
        key.range(of: "anthropic.", options: .backwards).map { String(key[$0.upperBound...]) } ?? key
    }

    /// `last` is one model call. Its input includes the cached tokens.
    private mutating func codex(_ message: [String: Any]) -> UsageReading? {
        guard message["method"] as? String == "thread/tokenUsage/updated",
              let params = message["params"] as? [String: Any],
              let usage = params["tokenUsage"] as? [String: Any],
              let last = usage["last"] as? [String: Any] else { return nil }
        let cached = Self.int(last["cachedInputTokens"]), written = Self.int(last["cacheWriteInputTokens"])
        let tokens = UsageTokens(input: max(0, Self.int(last["inputTokens"]) - cached - written),
            output: Self.int(last["outputTokens"]), cacheRead: cached, cacheWrite: written,
            reasoning: Self.int(last["reasoningOutputTokens"]))
        guard tokens.total > 0 else { return nil }
        // A rate-limit update can repeat the last call. Its range in the thread's cumulative count
        // identifies it even across turns. Adjacent calls merge into one range; late calls can fill gaps.
        if let thread = params["threadId"] as? String, let total = usage["total"] as? [String: Any],
           let end = total["totalTokens"] as? Int, let count = last["totalTokens"] as? Int, count > 0, end >= count {
            let range = (end - count)..<end
            guard countedCodexTokens[thread]?.contains(integersIn: range) != true else { return nil }
            countedCodexTokens[thread, default: IndexSet()].insert(integersIn: range)
        }
        return UsageReading(model: params["model"] as? String ?? "", tokens: tokens, costUSD: nil)
    }

    /// The prompt response's usage covers one turn. The session cost in
    /// usage_update is cumulative and not re-sent after a resume, so it is not used.
    /// ACP's token usage counts the cache inside the input, its total being input and output, while earlier agents
    /// sent it apart. FX names its counts its own way, sends no total, and counts the cache inside the input.
    private func acp(_ message: [String: Any], provider: HarnessProvider) -> UsageReading? {
        guard message["method"] == nil,
              let usage = (message["result"] as? [String: Any])?["usage"] as? [String: Any] else { return nil }
        let fx = provider == .fx
        let read = Self.int(usage[fx ? "cacheReadTokens" : "cachedReadTokens"])
        let written = Self.int(usage[fx ? "cacheWriteTokens" : "cachedWriteTokens"])
        let input = Self.int(usage["inputTokens"]), output = Self.int(usage["outputTokens"])
        let cacheInInput = fx || (usage["totalTokens"] != nil && Self.int(usage["totalTokens"]) == input + output)
        let tokens = UsageTokens(input: cacheInInput ? max(0, input - read - written) : input, output: output,
            cacheRead: read, cacheWrite: written, reasoning: Self.int(usage[fx ? "reasoningTokens" : "thoughtTokens"]))
        guard tokens.total > 0 else { return nil }
        return UsageReading(model: message["model"] as? String ?? "", tokens: tokens, costUSD: nil)
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }
}
