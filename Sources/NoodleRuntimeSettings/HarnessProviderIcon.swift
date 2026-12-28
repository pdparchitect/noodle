// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore

/// A provider-owned mark rather than a generic terminal symbol.
public struct HarnessProviderIcon: View {
    let provider: HarnessProvider

    public var body: some View {
        (provider == .apple ? Image(systemName: "apple.logo") : Image(assetName))
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
    }

    private var assetName: String {
        switch provider {
        case .apple:
            ""
        case .codex:
            "CodexHarness"
        case .claudeCode:
            "ClaudeHarness"
        case .fx:
            "FxHarness"
        case .grokBuild:
            "GrokHarness"
        case .muse:
            "MuseHarness"
        case .openCode:
            "OpenCodeHarness"
        case .antigravity:
            "AntigravityHarness"
        case .copilot:
            "CopilotHarness"
        case .devin:
            "DevinHarness"
        }
    }

    public init(provider: HarnessProvider) {
        self.provider = provider
    }
}
