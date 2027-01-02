// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The app's resume pointer, not Claude's transcript or the bot's workspace.
public struct ClaudeSessionState {
    private struct Persisted: Codable {
        let version: Int
        let sessionID: UUID
    }

    public let sessionID: UUID
    public private(set) var shouldResume: Bool
    private let url: URL
    private var initialized = false

    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url),
           let state = try? JSONDecoder().decode(Persisted.self, from: data), state.version == 1 {
            sessionID = state.sessionID
            shouldResume = true
        } else {
            sessionID = UUID()
            shouldResume = false
        }
    }

    /// Only persist after Claude acknowledges the actual session, never before launch.
    public mutating func confirm(sessionID confirmedID: UUID) throws {
        guard confirmedID == sessionID else { throw CocoaError(.coderInvalidValue) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(JSONEncoder().encode(Persisted(version: 1, sessionID: sessionID)), to: url)
        initialized = true
        shouldResume = true
    }

    /// Do not confuse authentication, quota, model, or transport failures with a missing session.
    public mutating func invalidateMissingSession(from message: [String: Any]) throws -> Bool {
        guard shouldResume, !initialized,
              message["type"] as? String == "result",
              message["subtype"] as? String == "error_during_execution",
              message["is_error"] as? Bool == true,
              message["num_turns"] as? Int == 0,
              let rawID = message["session_id"] as? String,
              UUID(uuidString: rawID) == sessionID else { return false }
        let expected = "No conversation found with session ID: \(sessionID.uuidString)".lowercased()
        let errors = (message["errors"] as? [String] ?? []) + [message["result"] as? String ?? ""]
        guard errors.contains(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expected
        }) else { return false }

        // Never remove another runtime's newer pointer. No transcript is deleted.
        if let data = try? Data(contentsOf: url),
           let current = try? JSONDecoder().decode(Persisted.self, from: data),
           current.sessionID == sessionID {
            try FileManager.default.removeItem(at: url)
        }
        shouldResume = false
        return true
    }
}

public enum ClaudeProtocol {
    /// Claude Code reports an expired or missing login as a failed turn, not as
    /// an exit, so the text is the only signal that restarting cannot help. On Amazon Bedrock it says it could not
    /// load AWS credentials when the messenger had no keys to give, because the sign-in ended.
    public static func isAuthenticationFailure(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["failed to authenticate", "oauth session expired", "401 oauth access token has expired",
                "not logged in", "please run /login", "login expired", "token revoked", "token has been revoked",
                "invalid authentication credentials",
                "invalid api key", "authentication_error", "could not load aws credentials"].contains(where: lower.contains)
    }

    /// Claude Code ends the turn with this text once the plan's limit is used up. A busy API
    /// (429 rate_limit_error, 529 overloaded_error) is retried and is not out of usage.
    public static func isUsageLimit(_ text: String) -> Bool {
        let lower = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return ["usage limit reached", "hit your limit", "hit your usage limit", "hit your session limit",
                "hit your weekly limit"].contains(where: lower.contains)
    }

    /// The older message, `Claude AI usage limit reached|<Unix seconds>`, carries when usage comes back.
    public static func usageLimitReset(_ text: String) -> Date? {
        guard isUsageLimit(text), let last = text.split(separator: "|").last, last.count < text.count,
              let seconds = TimeInterval(last.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
