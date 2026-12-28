// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

/// Both access modes accept only Anthropic's signed native Claude Code install.
public enum ClaudeExecutableTrust {
    public static func executable(at path: String, home: URL) throws -> URL {
        let officialLink = home.appendingPathComponent(".local/bin/claude").standardizedFileURL
        let requested = URL(fileURLWithPath: path).standardizedFileURL
        guard requested == officialLink else {
            throw HarnessSetupError("\(ProductIdentity.current.name) requires Claude Code’s official native installation.")
        }

        let executable = requested.resolvingSymlinksInPath()
        let versions = home.appendingPathComponent(".local/share/claude/versions", isDirectory: true)
            .standardizedFileURL
        let unsupported = HarnessSetupError("The Claude Code installation layout is unsupported or redirected.")
        let version: URL
        if executable.deletingLastPathComponent().standardizedFileURL == versions {
            version = executable
        } else {
            // Newer installs keep the version entry as a link into a matching claude.app.
            // Check the launcher's version as well as the final path after all redirects.
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: requested.path) else {
                throw unsupported
            }
            version = URL(fileURLWithPath: target, relativeTo: requested.deletingLastPathComponent()).standardizedFileURL
            let prefix = versions.path + "/bundles/" + version.lastPathComponent + "@"
            guard executable.path.hasPrefix(prefix),
                  executable.path.dropFirst(prefix.count).range(
                    of: #"\A[0-9a-f]+\.[0-9a-f]+/claude\.app/Contents/MacOS/claude\z"#,
                    options: .regularExpression
                  ) != nil else { throw unsupported }
        }
        guard version.deletingLastPathComponent().standardizedFileURL == versions,
              version.lastPathComponent.range(
                of: #"^[0-9]+(?:\.[0-9]+){1,3}(?:[-+][A-Za-z0-9.-]+)?$"#,
                options: .regularExpression
              ) != nil,
              executable.resolvingSymlinksInPath() == executable.standardizedFileURL else {
            throw unsupported
        }

        try verifySignature(executable)
        return executable
    }

    /// The publisher Anthropic signs Claude Code for Windows as, per its setup guide and the signed claude.exe.
    static let windowsPublisher = "Anthropic, PBC"

    public static func verifySignature(_ url: URL) throws {
        #if os(Windows)
        try HarnessSignatureVerification.verifyAuthenticode(url, publisher: windowsPublisher,
                                                            signatureName: "Claude Code’s Anthropic signature")
        #else
        let rule = "anchor apple generic and identifier \"com.anthropic.claude-code\" and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""
        try VerifiedExecutables.verify(url, requirement: rule) {
            guard HarnessSignatureVerification.unmet(url, requirement: rule) == nil else {
                throw HarnessSetupError("Claude Code’s Anthropic signature could not be verified.")
            }
        }
        #endif
    }
}
