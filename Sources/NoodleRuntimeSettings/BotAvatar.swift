// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import SwiftUI
import NoodleCore
import NoodleWallpaper

public enum BotAvatarPalette {
    public static let gradients = IconPalette.gradients
}

/// Shared by conversations, profiles and the native name menu.
public struct BotAvatar: View {
    public static let defaultSymbol = AgentRecord.defaultSymbol
    let agent: AgentRecord
    let size: CGFloat
    var showsShadow = true

    public var body: some View {
        IconBadge(
            appearance: IconAppearance(
                symbol: agent.avatarSymbolName,
                colour: agent.avatarColorIndex ?? agent.accentSeed,
                image: agent.avatarImageData
            ),
            symbol: Self.defaultSymbol,
            size: size,
            showsShadow: showsShadow
        )
    }

    @MainActor public static func menuImage(for agent: AgentRecord) -> NSImage? {
        let size: CGFloat = 16
        let renderer = ImageRenderer(content: BotAvatar(agent: agent, size: size, showsShadow: false).environment(\.displayScale, 2))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        let result = NSImage(cgImage: image, size: NSSize(width: size, height: size))
        result.isTemplate = false
        return result
    }

    public init(agent: AgentRecord, size: CGFloat, showsShadow: Bool = true) {
        self.agent = agent
        self.size = size
        self.showsShadow = showsShadow
    }
}

/// A departed bot’s initials, or a person icon when its name is unavailable.
public struct DepartedAuthorAvatar: View {
    let name: String?
    let size: CGFloat

    public init(name: String? = nil, size: CGFloat) {
        self.name = name
        self.size = size
    }

    public var body: some View {
        IconBadge(appearance: IconAppearance(), symbol: "person.fill", size: size,
                  initials: name.map(LinkAvatar.initials(of:)).flatMap { $0.isEmpty ? nil : $0 })
            .grayscale(1)
    }
}
