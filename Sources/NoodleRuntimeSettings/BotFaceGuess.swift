// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleBrand
import NoodleCore
import NoodleRuntime

extension VoicePresentationGuessing {
    /// Who a bot's name reads as, for a face that suits it; nil suits any face. Names the generator made need no guess.
    public func facePresentation(ofName name: String) async -> BotFacePresentation? {
        if let known = BotNameGenerator.presentation(of: name) { return known }
        switch await presentation(forName: name) {
        case .feminine: return .feminine
        case .masculine: return .masculine
        case nil: return nil
        }
    }

    /// A face for each of `names`, as `BotFaces.faces` gives them, reading the faces off the main actor.
    public func faces(for names: [String], avoiding worn: Set<Data>) async -> [Data?] {
        var presentations: [String: BotFacePresentation] = [:]
        for name in names { presentations[name] = await facePresentation(ofName: name) }
        return await Task.detached(priority: .utility) { [presentations] in
            BotFaces.faces(for: names, avoiding: worn) { presentations[$0] }
        }.value
    }
}
