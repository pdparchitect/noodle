// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

public enum CodexLaunch {
    /// Explicitly override inherited config for each Noodle runtime and probe.
    public static func appServerArguments(appsEnabled: Bool = false) -> [String] {
        // Codex has no environment switch for its usage reports; see HarnessProvider.reportingOffEnvironment.
        // Its plugins are ChatGPT's, synced from the account with a catalog of every plugin, tens of megabytes in
        // each bot, and made for ChatGPT's own pages; no bot uses them. Turned off as settings rather than with
        // --disable, which an older Codex that does not know a feature refuses to start with. A bot remembers in its
        // own memory.md, which the person can read, so Codex's memories stay off even where the person turned them on.
        ["app-server", "-c", "analytics.enabled=false", "-c", "features.plugins=false", "-c", "features.remote_plugin=false",
         "-c", "features.memories=false",
         appsEnabled ? "--enable" : "--disable", "apps"]
    }
}
