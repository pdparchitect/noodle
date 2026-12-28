// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension HarnessDistribution {
    /// As https://x.ai/cli/install.sh and install.ps1 read it: a plain version pointer and one
    /// executable. xAI publishes no checksum, so the signature check is the only verification.
    static let grokBuild = grokBuild(for: .current)

    static func grokBuild(for platform: HarnessPlatform) -> HarnessDistribution {
        let (name, program) = switch platform {
        case .macARM64: ("macos-aarch64", "grok")
        case .windowsX64: ("windows-x86_64.exe", "grok.exe")
        case .windowsARM64: ("windows-aarch64.exe", "grok.exe")
        }
        return HarnessDistribution(
            provider: .grokBuild, executablePath: program, isArchive: false,
            latest: URL(string: "https://x.ai/cli/stable")!, hosts: ["x.ai"],
            version: { HarnessVersionPolicy.latestVersion(provider: .grokBuild, data: $0) },
            addresses: { ("https://x.ai/cli/grok-\($0)-\(name)", nil) },
            expectation: { _, _ in nil },
            verify: { _, executable in try GrokExecutableTrust.verifySignature(executable) })
    }
}
