// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension HarnessDistribution {
    /// As https://claude.ai/install.sh reads it, and on Windows bootstrap.ps1: a plain version pointer, a
    /// manifest of per-platform checksums, and one executable.
    static let claudeCode = claudeCode(for: .current)

    static func claudeCode(for platform: HarnessPlatform) -> HarnessDistribution {
        let name: String, program: String
        switch platform {
        case .macARM64: (name, program) = ("darwin-arm64", "claude")
        case .windowsX64: (name, program) = ("win32-x64", "claude.exe")
        case .windowsARM64: (name, program) = ("win32-arm64", "claude.exe")
        }
        let base = "https://downloads.claude.ai/claude-code-releases/"
        return HarnessDistribution(
            provider: .claudeCode, executablePath: program, isArchive: false,
            latest: URL(string: base + "latest")!, hosts: ["downloads.claude.ai"],
            version: { HarnessVersionPolicy.latestVersion(provider: .claudeCode, data: $0) },
            addresses: { (base + "\($0)/\(name)/\(program)", base + "\($0)/manifest.json") },
            expectation: { _, data in
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let entry = (object?["platforms"] as? [String: Any])?[name] as? [String: Any]
                return expectation(sha256: entry?["checksum"] as? String, byteCount: (entry?["size"] as? NSNumber)?.int64Value)
            },
            verify: { _, executable in try ClaudeExecutableTrust.verifySignature(executable) })
    }
}
