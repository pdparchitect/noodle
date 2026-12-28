// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleHarnessExecution

#if os(Linux) || os(macOS) || os(Windows)
extension SandboxedHarnessConnection {
    convenience init(workspace: URL, logins: ServerLogins, profileOverride: UUID? = nil,
                     isolation: any HarnessIsolation = PlatformHarnessIsolation()) {
        self.init(workspace: workspace, profiles: logins.profiles, profileOverride: profileOverride, isolation: isolation,
                  loginEnvironment: logins.environment, prepareLogin: logins.prepare,
                  missingLogin: { HarnessSetupError("\($0.displayName) has no login on this server.") },
                  requireLogin: logins.requireSignIn, refusal: { provider in
            // Only what the server offers, whatever else the sandbox runs.
            ServerConfiguration.supported.contains(provider) ? nil
                : HarnessSetupError("noodled runs only \(ServerConfiguration.supported.map(\.displayName).joined(separator: " and ")).")
        })
    }
}
#endif
