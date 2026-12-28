// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

public enum GrokProtocol {
    public static let efforts: Set<String> = ["low", "medium", "high", "xhigh"]
    /// A bot remembers in its own memory.md, and works here: Grok's own memory, its cloud agents and its feedback
    /// tool, which sends to xAI, are off.
    public static let environment = ["GROK_MEMORY": "0", "GROK_CLOUD_AGENTS": "0",
                                     "GROK_FEEDBACK_ENABLED": "0", "GROK_SEND_FEEDBACK_TOOL": "0"].merging(updatesOff) { $1 }
    /// Grok never updates itself while Noodle runs it, for a bot or to ask about a login: Noodle updates its own copy, and
    /// Grok's own `grok update` updates the person's. Without a terminal it does not check anyway.
    public static let updatesOff = ["GROK_DISABLE_AUTOUPDATER": "1"]
    /// What Grok's documentation names as taking the place of the login it saved: an xAI key, or another auth file.
    public static let otherLogins = ["XAI_API_KEY", "GROK_CODE_XAI_API_KEY", "GROK_AUTH", "GROK_AUTH_PATH"]
    /// A restricted bot already runs in Noodle's sandbox, where Grok's own, with its helper, cannot start.
    public static let sandboxOff = ["GROK_SANDBOX": "off"]

    /// What a bot's Grok Build runs with after its executable: ACP over stdio, leading no other agents, with the model and
    /// effort chosen. Nil for a model or effort Grok Build does not take.
    public static func arguments(model: String?, effort: String?) -> [String]? {
        guard model.map(FxProtocol.validIdentifier) ?? true, effort.map(efforts.contains) ?? true else { return nil }
        return ["agent", "--no-leader"] + (model.map { ["--model", $0] } ?? []) + (effort.map { ["--reasoning-effort", $0] } ?? [])
            + ["stdio"]
    }

    /// A missing saved session needs confirmed context recovery, not a reconnect.
    /// Scope this to session/load; FS_NOT_FOUND elsewhere can describe a tool's input.
    /// Never include the provider's detail, which may contain private paths.
    public static func sessionLoadFailureDescription(_ error: [String: Any]) -> String? {
        let data = error["data"] as? [String: Any]
        guard data?["code"] as? String == "FS_NOT_FOUND" ||
                error["message"] as? String == "Session not found" else { return nil }
        return "Grok Build could not find this bot's saved session. Choose Kick to recover using conversation history. \(ProductIdentity.current.name) will ask before replacing the session. Automatic retries are paused; unfinished work is preserved."
    }

    public static func authenticationFailureDescription(_ error: [String: Any]) -> String? {
        guard (error["data"] as? [String: Any])?["http_status"] as? Int == 401 else { return nil }
        return "Grok Build needs you to sign in again. Choose Kick for sign-in options. Your session and unfinished work are preserved."
    }

    /// Classify the provider's billing failure without displaying its raw payload,
    /// which can include private account or request data. ACP uses an internal
    /// JSON-RPC error with the HTTP status in `data`, not in the RPC error code.
    public static func usageLimitDescription(_ error: [String: Any]) -> String? {
        let data = error["data"] as? [String: Any] ?? [:]
        guard data["http_status"] as? Int == 402 ||
                isUsageLimitMessage(data["message"] as? String) ||
                isUsageLimitMessage(error["message"] as? String) else { return nil }
        return usageLimitDetail
    }

    /// Grok also reports terminal failures through its extended session updates
    /// before completing the prompt's JSON-RPC request.
    public static func usageLimitDescription(fromUpdate update: [String: Any]) -> String? {
        switch update["sessionUpdate"] as? String {
        case "retry_state":
            guard update["type"] as? String == "failed",
                  update["error_type"] as? String == "api",
                  isUsageLimitMessage(update["message"] as? String) else { return nil }
        case "turn_completed":
            guard update["stop_reason"] as? String == "error",
                  isUsageLimitMessage(update["agent_result"] as? String) else { return nil }
        default: return nil
        }
        return usageLimitDetail
    }

    private static let usageLimitDetail = "Grok Build's usage limit has been reached. The bot resumes by itself once usage is available again. Unfinished work is preserved."

    private static func isUsageLimitMessage(_ message: String?) -> Bool {
        message?.localizedCaseInsensitiveContains("Grok Build usage balance exhausted") == true
    }

    /// ACP metadata is the source of truth, including model-specific efforts.
    /// Never return account metadata, tokens, machine details, or raw errors.
    public static func models(from initialization: [String: Any]) throws -> [HarnessModel] {
        guard let meta = initialization["_meta"] as? [String: Any],
              let state = meta["modelState"] as? [String: Any],
              let entries = state["availableModels"] as? [[String: Any]] else {
            throw HarnessSetupError("Grok Build returned no model catalogue.")
        }
        var seen: Set<String> = []
        return entries.compactMap { entry in
            guard let id = entry["modelId"] as? String, FxProtocol.validIdentifier(id),
                  seen.insert(id).inserted else { return nil }
            let details = entry["_meta"] as? [String: Any] ?? [:]
            var seenEfforts: Set<String> = []
            let options = (details["reasoningEfforts"] as? [[String: Any]] ?? []).compactMap { option -> HarnessEffort? in
                guard let id = option["id"] as? String, efforts.contains(id), seenEfforts.insert(id).inserted else { return nil }
                return HarnessEffort(id: id, description: option["description"] as? String ?? "")
            }
            let preferred = details["reasoningEffort"] as? String ?? ""
            return HarnessModel(id: id, displayName: entry["name"] as? String ?? id,
                                description: entry["description"] as? String ?? "Available through Grok Build.",
                                supportedEfforts: options,
                                defaultEffort: options.contains { $0.id == preferred } ? preferred : (options.first?.id ?? ""),
                                isDefault: id == state["currentModelId"] as? String)
        }
    }
}

public struct GrokInspectionResult: Codable, Sendable {
    public let executablePath: String?
    public let authenticated: Bool
    public let models: [HarnessModel]
    public init(executablePath: String?, authenticated: Bool, models: [HarnessModel]) {
        self.executablePath = executablePath
        self.authenticated = authenticated
        self.models = models
    }
}
