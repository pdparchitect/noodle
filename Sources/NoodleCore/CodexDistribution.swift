// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension HarnessDistribution {
    /// As https://chatgpt.com/codex/install.sh and install.ps1 read it: the GitHub release names
    /// the version, and OpenAI's release host serves the package and its checksums.
    static let codex = codex(for: .current)

    static func codex(for platform: HarnessPlatform) -> HarnessDistribution {
        let name: String, program: String
        switch platform {
        case .macARM64: (name, program) = ("aarch64-apple-darwin", "bin/codex")
        case .windowsX64: (name, program) = ("x86_64-pc-windows-msvc", "bin/codex.exe")
        case .windowsARM64: (name, program) = ("aarch64-pc-windows-msvc", "bin/codex.exe")
        }
        return HarnessDistribution(
            provider: .codex, executablePath: program, isArchive: true,
            latest: URL(string: "https://api.github.com/repos/openai/codex/releases/latest")!,
            hosts: ["api.github.com", "releases.openai.com"],
            version: { HarnessVersionPolicy.latestVersion(provider: .codex, data: $0) },
            addresses: {
                let base = "https://releases.openai.com/codex/releases/\($0)/"
                return (base + "codex-package-\(name).tar.gz", base + "codex-package_SHA256SUMS")
            },
            expectation: { release, data in expectation(sha256: listedDigest(of: release.artifact.lastPathComponent, in: data)) },
            verify: { _, executable in try CodexExecutableTrust.verifySignature(executable, identifier: "codex") })
    }
}
