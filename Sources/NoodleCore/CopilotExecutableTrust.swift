// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public enum CopilotExecutableTrust {
    public static func executable(at path: String, home: URL) throws -> URL {
        let expected = home.appendingPathComponent(".local/bin/copilot").standardizedFileURL
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url == expected, url.resolvingSymlinksInPath() == url else {
            throw HarnessSetupError("Copilot requires its official native installation at ~/.local/bin/copilot, without redirects.")
        }
        try verifySignature(url)
        return url
    }

    /// The publisher GitHub signs copilot.exe as, in the certificate's CN and O, for x64 and ARM64 alike.
    static let windowsPublisher = "GitHub, Inc."

    public static func verifySignature(_ url: URL) throws {
        #if os(Windows)
        try HarnessSignatureVerification.verifyAuthenticode(url, publisher: windowsPublisher, signatureName: "Copilot’s GitHub signature")
        #else
        let rule = "anchor apple generic and identifier \"copilot\" and certificate leaf[subject.OU] = \"VEKTX9H2N7\""
        try HarnessSignatureVerification.verify(url, requirement: rule, signatureName: "Copilot’s GitHub signature")
        #endif
    }
}
