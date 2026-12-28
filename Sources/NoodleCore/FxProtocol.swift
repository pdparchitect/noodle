// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// FX v0.0.8 uses ACP JSON-RPC over newline-delimited stdio.
public enum FxProtocol {
    /// Only known transport identifiers are surfaced; never echo arbitrary
    /// provider error payloads, which may contain account or request data.
    public static func turnFailureDescription(_ error: [String: Any]) -> String {
        let networkErrors: Set<String> = [
            "TlsInitializationFailed", "ConnectionSetupTimedOut", "UnknownHostName",
            "NameServerFailure", "NoAddressReturned", "DetectingNetworkConfigurationFailed",
            "AddressUnavailable", "ConnectionPending", "ConnectionRefused", "HostUnreachable",
            "NetworkUnreachable", "NetworkDown", "Timeout", "WouldBlock", "WriteFailed", "ReadFailed",
            "HttpConnectionClosing", "ConnectionResetByPeer", "ConnectionTimedOut", "SystemResumed"
        ]
        if let name = error["message"] as? String, networkErrors.contains(name) {
            return "FX's model connection was interrupted (\(name)). Use Kick in Settings → Harness to resume unfinished work."
        }
        return "FX could not complete the turn. Check FX's provider and model, then use Kick in Settings → Harness. Your unfinished work is preserved."
    }
    public static var initializeParameters: [String: Any] {
        ["protocolVersion": 1,
         "clientInfo": ["name": "noodle", "title": "Noodle", "version": "1"],
         "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false]]
    }
    /// FX owns native tools; no client filesystem/terminal service is exposed.
    /// A held safety review is a failed action, not a successfully handled wake.
    public static func reviewWasHeld(_ update: [String: Any]) -> Bool {
        guard update["sessionUpdate"] as? String == "tool_call_update",
              update["status"] as? String == "failed",
              let contents = update["content"] as? [[String: Any]] else { return false }
        return contents.contains { item in
            guard let content = item["content"] as? [String: Any],
                  let text = content["text"] as? String,
                  let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let error = object["error"] as? [String: Any] else { return false }
            return error["type"] as? String == "tool_review_held" && error["held"] as? Bool == true
        }
    }
    /// FX walks the workspace's ancestors for skills and reports every account
    /// folder the restricted sandbox hides, such as the login home's `.claude`,
    /// as an assistant message. Those roots are hidden by design. Returns the
    /// text without them, or nil when nothing else was reported. Problems with
    /// the bot's own skills, and unrecognized wording, are kept.
    public static func skillDiscoveryNotice(_ text: String) -> String? {
        let prefix = "skill discovery warning: "
        guard text.hasPrefix(prefix) else { return text }
        var kept = [String](), hidden = false, droppedRoot = false
        for clause in text.dropFirst(prefix.count).components(separatedBy: "; ") {
            if clause.hasPrefix("inventory incomplete because root \"") {
                droppedRoot = !clause.contains("/Noodle/Agents/")
                hidden = hidden || droppedRoot
            } else if !(droppedRoot && clause.hasPrefix("fix access to the root")) { droppedRoot = false }
            if !droppedRoot { kept.append(clause) }
        }
        guard hidden else { return text }
        // An omitted count and trace hint alone describe only the hidden roots.
        let reported = kept.filter { !$0.contains("additional diagnostic") && !$0.hasPrefix("relaunch with FX_TRACE") }
        return reported.isEmpty ? nil : prefix + kept.joined(separator: "; ")
    }
    public static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && !value.hasPrefix("-") &&
        value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    public static func models(from data: Data, defaultModel: String?) throws -> [HarnessModel] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["kind"] as? String == "models", let ids = object["ids"] as? [String] else {
            throw HarnessSetupError("FX returned an unsupported model catalogue.")
        }
        var seen: Set<String> = []
        return ids.filter { validIdentifier($0) && seen.insert($0).inserted }.map {
            HarnessModel(id: $0, displayName: $0, description: "Available through your FX provider.", supportedEfforts: [], defaultEffort: "", isDefault: $0 == defaultModel)
        }
    }

    /// Reads the list `fx teams` prints, such as `  2. Acme (acme) (default)`,
    /// where "(default)" marks the selected team. Nil unless every numbered
    /// line reads that way, in order, with at most one selected.
    public static func teams(from text: String) -> [FxTeam]? {
        var teams: [FxTeam] = []
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard let dot = line.firstIndex(of: "."), let number = Int(line[..<dot]) else { continue }
            guard number == teams.count + 1 else { return nil }
            var rest = line[line.index(after: dot)...].trimmingCharacters(in: .whitespaces)
            let selected = rest.hasSuffix(" (default)")
            if selected { rest.removeLast(" (default)".count) }
            guard rest.hasSuffix(")"), let open = rest.lastIndex(of: "(") else { return nil }
            let slug = String(rest[rest.index(after: open)..<rest.index(before: rest.endIndex)])
            let name = rest[..<open].trimmingCharacters(in: .whitespaces)
            guard validIdentifier(slug), !name.isEmpty else { return nil }
            teams.append(FxTeam(name: name, slug: slug, isSelected: selected))
        }
        guard !teams.isEmpty, teams.filter(\.isSelected).count <= 1 else { return nil }
        return teams
    }

    /// Restricted FX/Grok actions execute inside Agent Host's immutable OS
    /// sandbox. An ACP allow-once response cannot broaden that boundary.
    public static func permissionResponse(params: [String: Any], sessionID: String?, extendedAccess: Bool,
                                          restrictedAccess: Bool = false) -> [String: Any] {
        guard extendedAccess || restrictedAccess, let sessionID, params["sessionId"] as? String == sessionID,
              let options = params["options"] as? [[String: Any]],
              let option = options.first(where: { $0["kind"] as? String == "allow_once" }),
              let id = option["optionId"] as? String, !id.isEmpty else {
            return ["outcome": ["outcome": "cancelled"]]
        }
        return ["outcome": ["outcome": "selected", "optionId": id]]
    }

    public static func loginChallenge(_ text: String) -> HarnessSignInChallenge? {
        // A streaming read can end midway through a device code.
        let lines = Array(text.components(separatedBy: .newlines).dropLast())
        guard let raw = lines.first(where: { $0.hasPrefix("Open https://") }).map({ String($0.dropFirst(5)) }),
              let url = URL(string: raw), url.scheme == "https", url.host == "vercel.com",
              url.user == nil, url.password == nil, url.port == nil,
              let code = lines.first(where: { $0.hasPrefix("Code: ") }).map({ String($0.dropFirst(6)) }),
              !code.isEmpty, code.count <= 64 else { return nil }
        return HarnessSignInChallenge(url: url, code: code)
    }
}
