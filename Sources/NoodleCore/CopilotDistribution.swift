// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension HarnessDistribution {
    /// As https://gh.io/copilot-install reads it: the GitHub release names the
    /// version, and its assets carry the package and a SHA-256 listing. For Windows
    /// the release has a zip of one copilot.exe for each processor.
    static let copilot = copilot(for: .current)

    static func copilot(for platform: HarnessPlatform) -> HarnessDistribution {
        let name = platform.copilotName
        let (program, archive) = platform == .macARM64 ? ("copilot", "tar.gz") : ("copilot.exe", "zip")
        return HarnessDistribution(
            provider: .copilot, executablePath: program, isArchive: true,
            latest: URL(string: "https://api.github.com/repos/github/copilot-cli/releases/latest")!,
            hosts: ["api.github.com", "github.com", "release-assets.githubusercontent.com"],
            version: { HarnessVersionPolicy.latestVersion(provider: .copilot, data: $0) },
            addresses: {
                let base = "https://github.com/github/copilot-cli/releases/download/v\($0)/"
                return (base + "copilot-\(name).\(archive)", base + "SHA256SUMS.txt")
            },
            expectation: { release, data in expectation(sha256: listedDigest(of: release.artifact.lastPathComponent, in: data)) },
            verify: { _, executable in try CopilotExecutableTrust.verifySignature(executable) })
    }
}

extension HarnessPlatform {
    /// How GitHub names the platform in Copilot's releases, and Copilot the folder it unpacks its package in.
    var copilotName: String {
        switch self {
        case .macARM64: "darwin-arm64"
        case .windowsX64: "win32-x64"
        case .windowsARM64: "win32-arm64"
        }
    }
}
