// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension HarnessDistribution {
    /// As https://cli.devin.ai/install.sh and setup.ps1 read it: the current manifest names the version,
    /// and each version's own manifest the archive and its SHA-256. The archive holds the
    /// version folder, with the executable in bin; for Windows it is a zip.
    static let devin = devin(for: .current)

    static func devin(for platform: HarnessPlatform) -> HarnessDistribution {
        let (name, program, archive) = switch platform {
        case .macARM64: ("aarch64-apple-darwin", "bin/devin", "tar.gz")
        case .windowsX64: ("x86_64-pc-windows", "bin/devin.exe", "zip")
        case .windowsARM64: ("aarch64-pc-windows", "bin/devin.exe", "zip")
        }
        let base = "https://static.devin.ai/cli/"
        return HarnessDistribution(
            provider: .devin, executablePath: program, isArchive: true,
            latest: URL(string: base + "current/manifest.json")!, hosts: ["static.devin.ai"],
            version: { HarnessVersionPolicy.latestVersion(provider: .devin, data: $0) },
            addresses: { (base + "\($0)/devin-\($0)-\(name).\(archive)", base + "\($0)/manifest.json") },
            expectation: { release, data in
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["version"] as? String == release.version,
                      let entry = (object["platforms"] as? [String: Any])?[name] as? [String: Any],
                      // The address is derived here; a manifest that points elsewhere is a layout Noodle does not know.
                      (entry["url"] as? String).flatMap(URL.init(string:)) == release.artifact else { return nil }
                return expectation(sha256: entry["sha256"] as? String)
            },
            verify: { _, executable in try DevinExecutableTrust.verifySignature(executable) })
    }
}
