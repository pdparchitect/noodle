// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import NoodleCore

/// The device code a harness asks the user to enter on its own sign-in page.
public struct HarnessSignInChallengeView: View {
    let challenge: HarnessSignInChallenge
    @Environment(\.openURL) private var openURL

    public var body: some View {
        if challenge.code.isEmpty {
            // A page that returns to the app by itself opens at once; the button opens it again.
            Button("Open Sign-In Page") { openURL(challenge.url) }
                .task(id: challenge.url) { openURL(challenge.url) }
        } else {
            HStack {
                Text(challenge.code).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Button("Copy Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(challenge.code, forType: .string)
                }
                Button("Open Sign-In Page") { openURL(challenge.url) }
            }
            Text("Enter this code on the sign-in page.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    public init(challenge: HarnessSignInChallenge) {
        self.challenge = challenge
    }
}
