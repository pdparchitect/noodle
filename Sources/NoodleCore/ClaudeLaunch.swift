// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Fixed native arguments shared by the signed host and executable smoke tests.
public enum ClaudeLaunch {
    /// Names Noodle as the client, overwriting any inherited label. Claude Code otherwise
    /// labels a `-p` session `sdk-cli`, which currently uses a Claude plan's limits about
    /// twice as fast for the same tokens (anthropics/claude-code#97074, tracked in
    /// pdparchitect/noodle#233). Keep it until Anthropic says how labels are metered.
    // TODO(#233): Review anthropics/claude-code#97074. Drop this once Claude Code meters
    // `-p` sessions like interactive ones, or revert it if Anthropic says relabelling is not allowed.
    /// `CLAUDE_CODE_DISABLE_ARTIFACT` keeps Claude artifacts off for the whole run; see `deniedTools`.
    public static let environment = ["CLAUDE_CODE_ENTRYPOINT": "noodle", "CLAUDE_CODE_DISABLE_ARTIFACT": "1"]

    /// Claude artifacts are never used in Noodle: a bot delivers its work in its conversations, not as pages on
    /// claude.ai. Denying a tool by name takes it out of the session in every permission mode, the Artifact tools
    /// and every tool of the claude-artifacts server alike, and no settings file can allow it again.
    /// Nor does a bot act on the Claude account out of Noodle's sight: cloud agents, pushes to the account's phone,
    /// shared guides and published plugins. Its wakes are Noodle's, which outlive a restart and keep their limits, so
    /// Claude Code's own, which end with the process, are gone too.
    public static let deniedTools = ["Artifact", "ArtifactCheck", "ArtifactComments", "ArtifactData",
                                     "mcp__claude-artifacts", "mcp__claude-artifacts__*",
                                     "RemoteTrigger", "PushNotification", "ShareOnboardingGuide", "PublishPlugin", "SavePlugin",
                                     "CronCreate", "CronDelete", "CronList", "ScheduleWakeup"]

    public static func arguments(sessionID: UUID?, resumeSession: Bool, model: String?,
                                 effort: String?, restricted: Bool, appsEnabled: Bool = false,
                                 bedrockWorkspace: URL? = nil) throws -> [String] {
        guard let sessionID else { throw HarnessSetupError("Claude Code requires a valid session identifier.") }
        guard model.map(ClaudeCodeCapabilities.isValidModelIdentifier) ?? true else {
            throw HarnessSetupError("Unsupported Claude Code model identifier.")
        }
        guard effort.map({ ["low", "medium", "high", "xhigh", "max"].contains($0) }) ?? true else {
            throw HarnessSetupError("Unsupported Claude Code effort.")
        }
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
            "--verbose", "--permission-mode", "bypassPermissions", "--permission-prompts", "none",
            resumeSession ? "--resume" : "--session-id", sessionID.uuidString.lowercased()]
        if let model { arguments += ["--model", model] }
        if let effort { arguments += ["--effort", effort] }
        // Part of the system prompt, so it is given once and no message carries it.
        arguments += ["--append-system-prompt", MessengerDocumentation.sessionInstructions]
        // The host applies Seatbelt to the entire process tree. Claude's nested
        // Bash sandbox cannot be stacked inside it; keep the normal tool set.
        // The skills and plugins enabled on claude.ai are for the person's own sessions; a bot uses Noodle's, and
        // those include browser and computer skills for tools a bot does not have. Given here, the switches stop the
        // sync for this run only, so an unrestricted bot leaves the person's own synced copies where they are.
        // A bot's commits and pull requests carry no Claude attribution: no Co-Authored-By, PR text or session link.
        // Artifacts are off whatever the person enabled on claude.ai: given in --settings, no other file turns them on.
        // A bot remembers in its own memory.md, which the person can read, so Claude Code's hidden memory is off.
        var settings: [String: Any] = ["disableClaudeAiConnectors": !appsEnabled, "syncClaudeAiSkills": false, "syncClaudeAiPlugins": false,
                                       "attribution": false, "enableArtifact": false, "autoMemoryEnabled": false,
                                       "permissions": ["deny": deniedTools]]
        if restricted { settings["sandbox"] = ["enabled": false] }
        // On Bedrock, Claude Code asks the bot's Messenger for keys, again whenever they run out. The app mints
        // them from its own sign-in, which never enters the bot.
        if let bedrockWorkspace { settings["awsCredentialExport"] = BedrockLogin.credentialCommand(workspace: bedrockWorkspace) }
        arguments += ["--settings", String(decoding: try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]), as: UTF8.self)]
        return arguments
    }
}
