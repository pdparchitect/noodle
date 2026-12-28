// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension HarnessDistribution {
    /// As Meta's launcher reads it: the stable channel names a version, whose
    /// release manifest lists one native executable per platform with its
    /// SHA-256 and size. Noodle keeps that executable alone, without the
    /// self-updating shell launcher the Agent Host refuses to run anyway, or the
    /// PowerShell launcher on Windows.
    static let muse = muse(for: .current)

    static func muse(for platform: HarnessPlatform) -> HarnessDistribution {
        let (file, key, program) = switch platform {
        case .macARM64: ("muse-aarch64-macos", "aarch64_macos", "muse")
        case .windowsX64: ("muse-x86-windows.exe", "x86_windows", "muse.exe")
        case .windowsARM64: ("muse-aarch64-windows.exe", "aarch64_windows", "muse.exe")
        }
        let base = "https://lookaside.facebook.com/lookaside/muse/download/?channel=muse&version="
        return HarnessDistribution(
            provider: .muse, executablePath: program, isArchive: false,
            latest: URL(string: "https://api.meta.ai/muse-code/channels/muse-stable")!,
            hosts: ["api.meta.ai", "lookaside.facebook.com"],
            version: { HarnessVersionPolicy.latestVersion(provider: .muse, data: $0) },
            addresses: { (base + "\($0)&file=\(file)", base + "\($0)&file=manifest.json") },
            expectation: { release, data in
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["version"] as? String == release.version, object["checksum_algorithm"] as? String == "sha256",
                      let entry = (object["artifacts"] as? [String: Any])?[key] as? [String: Any],
                      // The address is derived here; a manifest that points elsewhere is a layout Noodle does not know.
                      (entry["url"] as? String).flatMap(URL.init(string:)) == release.artifact else { return nil }
                return expectation(sha256: entry["checksum"] as? String, byteCount: (entry["size"] as? NSNumber)?.int64Value)
            },
            verify: { _, executable in try MuseExecutableTrust.verifySignature(executable) })
    }
}
