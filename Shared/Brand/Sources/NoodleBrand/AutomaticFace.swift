// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A new bot's face, which follows its name until a picture is chosen for it, on Mobile and Windows.
public struct AutomaticFace: Sendable {
    /// The face put on the bot; a picture other than this one was chosen.
    public private(set) var worn: Data?

    public init() {}

    /// Puts a face that suits `name` in `picture`, one `isWorn` does not say another bot wears while any is left.
    /// `fresh` brings another face even when the one worn still suits the name, as for another generated name.
    public mutating func follow(name: String, picture: inout Data?, isWorn: (Data) -> Bool, fresh: Bool = false) {
        guard picture == worn else { return }
        var used = Set(BotFaces.all.map(\.imageData).filter(isWorn))
        if fresh, let worn { used.insert(worn) }
        worn = BotFaces.fitting(BotNameGenerator.presentation(of: name) ?? nil, current: fresh ? nil : worn, avoiding: used)
        picture = worn
    }
}
