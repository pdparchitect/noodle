// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public enum AntigravityExecutableTrust {
    public static func executable(at path: String, home: URL) throws -> URL {
        let expected = home.appendingPathComponent(".local/bin/agy").standardizedFileURL
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url == expected, url.resolvingSymlinksInPath() == url else {
            throw HarnessSetupError("Antigravity requires its official native installation at ~/.local/bin/agy, without redirects.")
        }
        try verifySignature(url)
        return url
    }

    /// The publisher Google signs agy.exe as, in the certificate's CN and O: seen on the 1.6.4 Windows builds for x64 and
    /// ARM64, read without running them.
    static let windowsPublisher = "Google LLC"

    public static func verifySignature(_ url: URL) throws {
        #if os(Windows)
        try HarnessSignatureVerification.verifyAuthenticode(url, publisher: windowsPublisher, signatureName: "Antigravity’s Google signature")
        #else
        let rule = "anchor apple generic and identifier \"cli\" and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""
        try HarnessSignatureVerification.verify(url, requirement: rule, signatureName: "Antigravity’s Google signature")
        #endif
    }
}
